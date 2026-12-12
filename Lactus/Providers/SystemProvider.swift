import Darwin
import Foundation
import Observation
import os

/// CPU, paměť, teplota a doba běhu. Používá jen veřejné Mach API (host_statistics64,
/// host_processor_info, task_info, thread_info) a ProcessInfo.
@Observable @MainActor
final class SystemProvider: SensorProvider {
    let id = "system"
    let title = "Systém"
    let systemImage = "cpu"
    private(set) var metrics: [Metric] = []
    private(set) var series: [MetricSeries] = []

    private var timer: Timer?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var lastPressure: DispatchSource.MemoryPressureEvent?
    private var lastPressureDate: Date?
    /// Host port si držíme jednou. Každé volání mach_host_self() přidává referenci, kterou by bylo potřeba uvolnit.
    private let host = mach_host_self()
    private var previousTicks: [CPUTicks] = []
    private var cpuReadError: kern_return_t?
    private var cpuHistory: [Sample] = []
    private var memoryHistory: [Sample] = []

    // Pro přehled: čísla, ze kterých vznikají řádky metrik, bez převodu na text.
    private(set) var cpuNow: Double?
    private(set) var perCoreHistory: [[Sample]] = []
    private(set) var memory: MemorySnapshot?
    private(set) var thermal: ProcessInfo.ThermalState = .nominal

    /// Složení paměti v bajtech (host_statistics64) a celková RAM (ProcessInfo.physicalMemory).
    struct MemorySnapshot {
        let physical: UInt64
        let wired: UInt64
        let active: UInt64
        let compressed: UInt64
        let inactive: UInt64
        let free: UInt64
        var used: UInt64 { wired + active + compressed }
    }

    private struct CPUTicks {
        var user: UInt32
        var system: UInt32
        var nice: UInt32
        var idle: UInt32
    }

    private struct CPUUsage {
        let total: Double
        let perCore: [Double]
    }

    private struct VMSnapshot {
        let free: UInt64
        let active: UInt64
        let inactive: UInt64
        let wired: UInt64
        let compressed: UInt64
    }

    func start() {
        refresh()
        // Jediný takt 1 s. Teplotní stupeň se čte při každém tiku, vlastní notifikace by rozbila
        // interval mezi vzorky CPU.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            // Fronta je .main, takže jsme na hlavním vlákně.
            MainActor.assumeIsolated {
                guard let self, let event = self.pressureSource?.data else { return }
                self.lastPressure = event
                self.lastPressureDate = Date()
            }
        }
        source.resume()
        pressureSource = source
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pressureSource?.cancel()
        pressureSource = nil
        previousTicks = []
        cpuNow = nil
    }

    // MARK: - Sběr

    private func refresh() {
        let info = ProcessInfo.processInfo
        let now = Date()
        var m: [Metric] = []
        thermal = info.thermalState

        // Teplota: jediné, co iOS veřejně dává, je čtyřstupňová škála.
        m.append(.available("thermal", "Stupeň zahřívání", thermalText(info.thermalState),
                            source: "ProcessInfo.thermalState",
                            info: "Jen čtyři stupně: normální, zvýšený, vážný, kritický. Nejsou to °C. Při vážném a kritickém iOS sám škrtí výkon a jas."))

        // CPU
        m.append(.available("cores", "Jádra CPU", "\(info.activeProcessorCount) aktivních z \(info.processorCount)",
                            source: "ProcessInfo.processorCount"))
        if let p = Sysctl.integer("hw.perflevel0.physicalcpu"), let e = Sysctl.integer("hw.perflevel1.physicalcpu") {
            m.append(.available("layout", "Rozložení jader", "\(p) výkonná + \(e) úsporná",
                                source: "sysctl hw.perflevel*"))
        }

        if let usage = sampleSystemCPU() {
            cpuHistory.append(Sample(date: now, value: usage.total))
            trim(&cpuHistory)
            cpuNow = usage.total
            if perCoreHistory.count != usage.perCore.count {
                perCoreHistory = Array(repeating: [], count: usage.perCore.count)
            }
            for (i, value) in usage.perCore.enumerated() {
                perCoreHistory[i].append(Sample(date: now, value: value))
                trim(&perCoreHistory[i])
            }
            m.append(.derived("cpu", "Zatížení CPU (celý systém)", Fmt.percent(usage.total, 0),
                              note: "Rozdíl tiků host_processor_info za poslední sekundu"))
            m.append(.derived("percore", "Zatížení po jádrech",
                              usage.perCore.map { Fmt.num($0, 0) }.joined(separator: " · ") + " %",
                              note: "Stejný zdroj po jednotlivých jádrech v pořadí, jak je vrací systém",
                              info: "Které z jader jsou výkonná a které úsporná, iOS u jednotlivých čísel neříká."))
        } else if let err = cpuReadError {
            m.append(.unavailable("cpu", "Zatížení CPU (celý systém)",
                                  "host_processor_info vrátilo chybu \(err); tato verze iOS údaj neposkytuje."))
        } else {
            m.append(.derived("cpu", "Zatížení CPU (celý systém)", "měří se…",
                              note: "Potřebuje dva vzorky tiků v odstupu 1 s"))
        }

        if let appCPU = sampleAppCPU() {
            m.append(.derived("appcpu", "Zatížení CPU (tato aplikace)", Fmt.percent(appCPU, 1),
                              note: "Součet přes vlákna Lactusu (thread_info); 100 % = jedno jádro",
                              info: "Na rozdíl od zatížení celého systému (0–100 % všech jader) může tohle číslo přesáhnout 100 %, když aplikace naplno vytíží víc jader. Lactus sám sebe měří, takže číslo zahrnuje i práci na měření."))
        }

        // Paměť
        let physical = info.physicalMemory
        m.append(.available("ram", "Fyzická paměť", Fmt.bytes(Int64(physical), memory: true),
                            source: "ProcessInfo.physicalMemory",
                            info: "Celá RAM zařízení. Jedna aplikace z ní dostane jen část; kolik, ukazuje řádek Ještě smí alokovat."))
        if let vm = sampleVM() {
            let used = vm.active + vm.wired + vm.compressed
            memory = MemorySnapshot(physical: physical, wired: vm.wired, active: vm.active,
                                    compressed: vm.compressed, inactive: vm.inactive, free: vm.free)
            memoryHistory.append(Sample(date: now, value: Double(used) / Double(physical) * 100))
            trim(&memoryHistory)
            m.append(.derived("used", "Použitá paměť", Fmt.bytes(Int64(used), memory: true),
                              note: "aktivní + pevně přidělená + komprimovaná (host_statistics64)"))
            m.append(.available("free", "Volná paměť", Fmt.bytes(Int64(vm.free), memory: true),
                                source: "host_statistics64 free_count"))
            m.append(.available("inactive", "Neaktivní (uvolnitelná)", Fmt.bytes(Int64(vm.inactive), memory: true),
                                source: "host_statistics64 inactive_count"))
            m.append(.available("wired", "Pevně přidělená (wired)", Fmt.bytes(Int64(vm.wired), memory: true),
                                source: "host_statistics64 wire_count"))
            m.append(.available("compressed", "Komprimovaná", Fmt.bytes(Int64(vm.compressed), memory: true),
                                source: "host_statistics64 compressor_page_count"))
        } else {
            m.append(.unavailable("vm", "Statistika paměti", "host_statistics64 vrátilo chybu."))
        }
        if let footprint = appFootprint() {
            m.append(.available("appmem", "Paměť této aplikace", Fmt.bytes(Int64(footprint), memory: true),
                                source: "task_info phys_footprint",
                                info: "Stejné číslo, podle kterého iOS rozhoduje, jestli aplikaci kvůli paměti ukončí."))
        }
        let headroom = os_proc_available_memory()
        if headroom > 0 {
            m.append(.available("headroom", "Ještě smí alokovat", Fmt.bytes(Int64(headroom), memory: true),
                                source: "os_proc_available_memory()",
                                info: "Kolik paměti může Lactus ještě zabrat, než ho iOS ukončí. Limit se mění podle zařízení a podle toho, co dalšího běží."))
        }
        m.append(.available("mempressure", "Tlak paměti v systému", pressureText(),
                            source: "DispatchSource.makeMemoryPressureSource",
                            info: "iOS hlásí jen změny mezi třemi stupni: normální, varování, kritický. Číslo neexistuje. Dokud nepřijde žádná změna, Lactus nemůže vědět víc než to, že od spuštění varování nebylo."))

        // Čas
        m.append(.available("uptime", "Doba běhu (bdělý stav)", Fmt.duration(info.systemUptime),
                            source: "ProcessInfo.systemUptime",
                            info: "Čas od posledního startu bez spánku. iPhone spí častěji, než by se zdálo, proto bývá výrazně kratší než doba od startu včetně spánku."))
        if let boot = Sysctl.bootTime() {
            m.append(.available("boot", "Poslední start", Fmt.date(boot), source: "sysctl kern.boottime"))
            m.append(.derived("wall", "Doba od startu (včetně spánku)", Fmt.duration(now.timeIntervalSince(boot)),
                              note: "Nyní − kern.boottime"))
        }
        let v = info.operatingSystemVersion
        m.append(.available("os", "Systém", "iOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : ""),
                            source: "ProcessInfo.operatingSystemVersion"))
        if let build = Sysctl.string("kern.osversion") {
            m.append(.available("build", "Sestavení systému", build, source: "sysctl kern.osversion"))
        }

        // Frekvence: zkusíme, ale na iOS to selže. Výsledek ukážeme podle pravdy.
        if let freq = Sysctl.integer("hw.cpufrequency"), freq > 0 {
            m.append(.available("freq", "Frekvence CPU", Fmt.num(Double(freq) / 1e9, 2) + " GHz",
                                source: "sysctl hw.cpufrequency"))
        } else {
            m.append(.unavailable("freq", "Frekvence CPU",
                                  "sysctl hw.cpufrequency na iOS vrací chybu; takt není zveřejněn."))
        }

        m += [
            .unavailable("soctemp", "Teplota CPU / GPU / SoC (°C)",
                         "iOS nemá veřejný teploměr. Jediný signál je čtyřstupňový thermalState výše."),
            .unavailable("procs", "Seznam procesů a jejich zátěž",
                         "Sandbox: aplikace vidí jen svůj vlastní proces."),
            .unavailable("gpu", "Vytížení GPU",
                         "Bez veřejného API; Metal counters měří jen práci vlastní aplikace."),
            .unavailable("ane", "Vytížení Neural Engine", "Bez veřejného API."),
            .unavailable("mempct", "Tlak paměti v procentech",
                         "iOS ho dává jen jako tři stupně (viz výše), ne jako číslo."),
        ]

        metrics = m
        series = [
            MetricSeries(id: "cpu", name: "CPU (systém)", unit: "%", samples: cpuHistory, range: 0...100),
            MetricSeries(id: "mem", name: "Použitá paměť", unit: "%", samples: memoryHistory, range: 0...100),
        ]
    }

    private func trim(_ samples: inout [Sample]) {
        if samples.count > 120 { samples.removeFirst(samples.count - 120) }
    }

    private func pressureText() -> String {
        guard let event = lastPressure, let date = lastPressureDate else { return "bez varování od spuštění" }
        let level: String
        if event.contains(.critical) {
            level = "kritický"
        } else if event.contains(.warning) {
            level = "varování"
        } else {
            level = "normální"
        }
        return "\(level) (od \(date.formatted(date: .omitted, time: .shortened)))"
    }

    private func thermalText(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Normální"
        case .fair: return "Zvýšený"
        case .serious: return "Vážný"
        case .critical: return "Kritický"
        @unknown default: return "Neznámý"
        }
    }

    // MARK: - Mach API

    private func readTicks() -> [CPUTicks]? {
        var cpuInfo: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        var cpuCount: natural_t = 0
        let kr = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &cpuInfo, &infoCount)
        guard kr == KERN_SUCCESS, let cpuInfo else {
            cpuReadError = kr
            return nil
        }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: cpuInfo),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.size))
        }
        cpuReadError = nil
        let stride = Int(CPU_STATE_MAX)
        return (0..<Int(cpuCount)).map { i in
            let b = i * stride
            return CPUTicks(
                user: UInt32(bitPattern: cpuInfo[b + Int(CPU_STATE_USER)]),
                system: UInt32(bitPattern: cpuInfo[b + Int(CPU_STATE_SYSTEM)]),
                nice: UInt32(bitPattern: cpuInfo[b + Int(CPU_STATE_NICE)]),
                idle: UInt32(bitPattern: cpuInfo[b + Int(CPU_STATE_IDLE)])
            )
        }
    }

    private func sampleSystemCPU() -> CPUUsage? {
        guard let current = readTicks() else { return nil }
        defer { previousTicks = current }
        guard previousTicks.count == current.count, !previousTicks.isEmpty else { return nil }

        var perCore: [Double] = []
        var busyTotal = 0.0
        var allTotal = 0.0
        for (p, c) in zip(previousTicks, current) {
            let busy = Double(c.user &- p.user) + Double(c.system &- p.system) + Double(c.nice &- p.nice)
            let idle = Double(c.idle &- p.idle)
            let total = busy + idle
            perCore.append(total > 0 ? busy / total * 100 : 0)
            busyTotal += busy
            allTotal += total
        }
        return CPUUsage(total: allTotal > 0 ? busyTotal / allTotal * 100 : 0, perCore: perCore)
    }

    private func sampleAppCPU() -> Double? {
        var threadList: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &threadList, &threadCount) == KERN_SUCCESS, let threadList else {
            return nil
        }
        defer {
            // Každé vlákno v seznamu je send right; bez uvolnění by počet referencí rostl každou sekundu.
            for i in 0..<Int(threadCount) {
                mach_port_deallocate(mach_task_self_, threadList[i])
            }
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threadList),
                          vm_size_t(Int(threadCount) * MemoryLayout<thread_t>.size))
        }
        var total = 0.0
        for i in 0..<Int(threadCount) {
            var info = thread_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    thread_info(threadList[i], thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
                }
            }
            guard kr == KERN_SUCCESS, info.flags & TH_FLAGS_IDLE == 0 else { continue }
            total += Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100
        }
        return total
    }

    private func sampleVM() -> VMSnapshot? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let page = UInt64(vm_kernel_page_size)
        return VMSnapshot(
            free: UInt64(stats.free_count) * page,
            active: UInt64(stats.active_count) * page,
            inactive: UInt64(stats.inactive_count) * page,
            wired: UInt64(stats.wire_count) * page,
            compressed: UInt64(stats.compressor_page_count) * page
        )
    }

    private func appFootprint() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }
}
