import SwiftUI

// Přehled ve stylu správce úloh: jeden řádek na prostředek s malým grafem,
// ťuknutí otevře velký graf a hlavní čísla. Všechno pochází ze stejných poskytovatelů
// a metrik jako záložka Expert; přehled nic nového nevymýšlí, jen to jinak skládá.

enum ResourceKind: String, CaseIterable, Hashable, Identifiable {
    case cpu, memory, storage, network, battery
    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: return "Procesor"
        case .memory: return "Paměť"
        case .storage: return "Úložiště"
        case .network: return "Síť"
        case .battery: return "Baterie"
        }
    }

    /// Každý prostředek má jednu barvu, stejně jako ve správci úloh. V tmavém režimu světlejší odstín.
    var color: Color {
        switch self {
        case .cpu: return .adaptive(light: (0.07, 0.45, 0.80), dark: (0.35, 0.65, 1.0))
        case .memory: return .adaptive(light: (0.55, 0.25, 0.70), dark: (0.78, 0.55, 0.95))
        case .storage: return .adaptive(light: (0.30, 0.58, 0.15), dark: (0.55, 0.82, 0.35))
        case .network: return .adaptive(light: (0.70, 0.40, 0.10), dark: (0.95, 0.65, 0.30))
        case .battery: return .adaptive(light: (0.10, 0.55, 0.45), dark: (0.35, 0.82, 0.70))
        }
    }
}

private extension Color {
    static func adaptive(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}

/// Jedna čára grafu.
struct GraphLine {
    var samples: [Sample]
    var color: Color
    var dashed = false
    var filled = true
}

/// Co se o prostředku ukáže: hodnota, řádek pod ní a graf.
struct ResourceSnapshot {
    let kind: ResourceKind
    var value: String = "—"
    var detail: String = ""
    var lines: [GraphLine] = []
    /// Délka okna grafu v sekundách.
    var window: TimeInterval = 60
    /// Rozsah osy y. `nil` = podle dat (síť).
    var scale: ClosedRange<Double>? = 0...100
    /// Statická úroveň místo časové řady (úložiště: obsazená část 0–1).
    var level: Double?
    var windowText = "60 sekund"
    var topText = "100 %"
    var axisText = "% využití"
}

@MainActor
struct ResourceData {
    let monitor: Monitor

    private func provider<T>(_ type: T.Type) -> T? {
        monitor.providers.lazy.compactMap { $0 as? T }.first
    }

    func metric(_ provider: String, _ id: String) -> Metric? {
        monitor.providers.first { $0.id == provider }?.metrics.first { $0.id == id }
    }

    func value(_ provider: String, _ id: String) -> String? {
        metric(provider, id)?.value
    }

    func snapshot(_ kind: ResourceKind) -> ResourceSnapshot {
        var s = ResourceSnapshot(kind: kind)
        switch kind {
        case .cpu:
            let system = provider(SystemProvider.self)
            if let cpu = system?.cpuNow { s.value = Fmt.percent(cpu, 0) }
            s.lines = [GraphLine(samples: system?.series.first { $0.id == "cpu" }?.samples ?? [], color: kind.color)]
            let cores = system?.perCoreHistory.count ?? ProcessInfo.processInfo.activeProcessorCount
            s.detail = "\(cores) jader · teplota \(thermalWord(system?.thermal ?? .nominal))"

        case .memory:
            let system = provider(SystemProvider.self)
            if let mem = system?.memory {
                s.value = Fmt.percent(Double(mem.used) / Double(mem.physical) * 100, 0)
                s.detail = Fmt.bytes(Int64(mem.used), memory: true) + " z " + Fmt.bytes(Int64(mem.physical), memory: true)
            }
            s.lines = [GraphLine(samples: system?.series.first { $0.id == "mem" }?.samples ?? [], color: kind.color)]
            s.axisText = "% použité paměti"

        case .storage:
            let storage = provider(StorageProvider.self)
            if let used = storage?.usedBytes, let total = storage?.totalBytes, total > 0 {
                let fraction = Double(used) / Double(total)
                s.level = fraction
                s.value = Fmt.percent(fraction * 100, 0)
                s.detail = Fmt.bytes(used) + " z " + Fmt.bytes(total)
            }
            s.axisText = "% obsazeno"
            s.windowText = "kapacita"

        case .network:
            let network = provider(NetworkProvider.self)
            if let rx = network?.rxRate, let tx = network?.txRate {
                s.value = "↓ " + Fmt.rate(rx)
                s.detail = "↑ " + Fmt.rate(tx) + (value("network", "iface").map { " · " + $0 } ?? "")
            } else {
                s.detail = value("network", "status") ?? ""
            }
            s.lines = [
                GraphLine(samples: network?.rxHistory ?? [], color: kind.color),
                GraphLine(samples: network?.txHistory ?? [], color: kind.color, dashed: true, filled: false),
            ]
            let peak = max(network?.rxHistory.suffix(60).map(\.value).max() ?? 0,
                           network?.txHistory.suffix(60).map(\.value).max() ?? 0)
            let top = niceCeiling(max(peak, 10_000)) // aspoň 10 kB/s, ať ticho nevypadá jako provoz
            s.scale = 0...top
            s.topText = Fmt.rate(top)
            s.axisText = "↓ plná čára · ↑ čárkovaná"

        case .battery:
            let battery = provider(BatteryProvider.self)
            let samples = battery?.series.first?.samples ?? []
            s.lines = [GraphLine(samples: samples, color: kind.color)]
            if let level = value("battery", "level") { s.value = level }
            s.detail = [value("battery", "state"), value("battery", "eta")].compactMap { $0 }.joined(separator: " · ")
            let span = max(600, (samples.last?.date ?? .now).timeIntervalSince(samples.first?.date ?? .now))
            s.window = span
            s.windowText = Fmt.duration(span)
            s.axisText = "% nabití (po 5 %)"
        }
        return s
    }

    private func thermalWord(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "normální"
        case .fair: return "zvýšená"
        case .serious: return "vážná"
        case .critical: return "kritická"
        @unknown default: return "neznámá"
        }
    }

    /// Zaokrouhlí nahoru na 1, 2 nebo 5 × 10ⁿ, jako měřítko ve správci úloh.
    private func niceCeiling(_ v: Double) -> Double {
        let exponent = pow(10, floor(log10(v)))
        for step in [1.0, 2.0, 5.0, 10.0] where step * exponent >= v {
            return step * exponent
        }
        return 10 * exponent
    }
}

// MARK: - Seznam

struct OverviewView: View {
    @Environment(Monitor.self) private var monitor
    let onExpert: () -> Void
    /// `-LactusDetail cpu` otevře rovnou detail (jen pro snímky obrazovky v CI).
    @State private var path: [ResourceKind] = UserDefaults.standard.string(forKey: "LactusDetail")
        .flatMap(ResourceKind.init(rawValue:)).map { [$0] } ?? []

    var body: some View {
        let data = ResourceData(monitor: monitor)
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(ResourceKind.allCases) { kind in
                        NavigationLink(value: kind) {
                            ResourceRow(snapshot: data.snapshot(kind))
                        }
                    }
                }
                Section {
                    Button(action: onExpert) {
                        Label("Všechny hodnoty a jejich původ", systemImage: "list.bullet.rectangle")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Přehled")
            .navigationDestination(for: ResourceKind.self) { kind in
                ResourceDetailView(kind: kind, onExpert: onExpert)
            }
            .toolbar {
                LactusCloseToolbar()
                ToolbarItem(placement: .topBarTrailing) { PauseButton() }
            }
        }
    }
}

struct PauseButton: View {
    @Environment(Monitor.self) private var monitor

    var body: some View {
        Button {
            monitor.toggle()
        } label: {
            Image(systemName: monitor.isRunning ? "pause.fill" : "play.fill")
        }
        .accessibilityLabel(monitor.isRunning ? "Pozastavit měření" : "Spustit měření")
    }
}

private struct ResourceRow: View {
    let snapshot: ResourceSnapshot

    var body: some View {
        HStack(spacing: 14) {
            ResourceGraph(snapshot: snapshot, grid: (4, 3))
                .frame(width: 76, height: 50)
            VStack(alignment: .leading, spacing: 2) {
                Text(snapshot.kind.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(snapshot.value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if !snapshot.detail.isEmpty {
                    Text(snapshot.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Graf

/// Graf ve stylu správce úloh: mřížka, rámeček v barvě prostředku, plocha pod čarou.
/// Nejnovější vzorek je vpravo, starší odjíždějí doleva.
struct ResourceGraph: View {
    let snapshot: ResourceSnapshot
    var grid: (columns: Int, rows: Int) = (10, 6)

    var body: some View {
        let color = snapshot.kind.color
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(rect), with: .color(color.opacity(0.05)))

            var gridPath = Path()
            for i in 1..<grid.columns {
                let x = rect.width * CGFloat(i) / CGFloat(grid.columns)
                gridPath.move(to: CGPoint(x: x, y: 0))
                gridPath.addLine(to: CGPoint(x: x, y: rect.height))
            }
            for i in 1..<grid.rows {
                let y = rect.height * CGFloat(i) / CGFloat(grid.rows)
                gridPath.move(to: CGPoint(x: 0, y: y))
                gridPath.addLine(to: CGPoint(x: rect.width, y: y))
            }
            context.stroke(gridPath, with: .color(color.opacity(0.14)), lineWidth: 0.5)

            if let level = snapshot.level {
                let y = rect.height * (1 - CGFloat(min(max(level, 0), 1)))
                let fill = Path(CGRect(x: 0, y: y, width: rect.width, height: rect.height - y))
                context.fill(fill, with: .color(color.opacity(0.22)))
                var top = Path()
                top.move(to: CGPoint(x: 0, y: y))
                top.addLine(to: CGPoint(x: rect.width, y: y))
                context.stroke(top, with: .color(color), lineWidth: 1.5)
            }

            for line in snapshot.lines {
                draw(line, in: rect, context: &context)
            }

            context.stroke(Path(rect), with: .color(color.opacity(0.55)), lineWidth: 1)
        }
        .clipShape(Rectangle())
        .accessibilityHidden(true)
    }

    private func draw(_ line: GraphLine, in rect: CGRect, context: inout GraphicsContext) {
        guard let end = line.samples.last?.date else { return }
        let start = end.addingTimeInterval(-snapshot.window)
        let visible = line.samples.filter { $0.date >= start.addingTimeInterval(-2) }
        guard visible.count >= 2 else { return }
        let range = snapshot.scale ?? 0...max(1, visible.map(\.value).max() ?? 1)
        let rect = rect.insetBy(dx: 0, dy: 1.5) // aby čára na 100 % nesplynula s rámečkem
        func point(_ s: Sample) -> CGPoint {
            let x = rect.width * CGFloat(s.date.timeIntervalSince(start) / snapshot.window)
            let t = (s.value - range.lowerBound) / max(range.upperBound - range.lowerBound, .ulpOfOne)
            return CGPoint(x: x, y: rect.minY + rect.height * (1 - CGFloat(min(max(t, 0), 1))))
        }
        var stroke = Path()
        stroke.addLines(visible.map(point))
        if line.filled {
            var area = stroke
            area.addLine(to: CGPoint(x: point(visible.last!).x, y: rect.maxY))
            area.addLine(to: CGPoint(x: point(visible.first!).x, y: rect.maxY))
            area.closeSubpath()
            context.fill(area, with: .color(line.color.opacity(0.18)))
        }
        context.stroke(stroke, with: .color(line.color),
                       style: StrokeStyle(lineWidth: 1.5, lineJoin: .round, dash: line.dashed ? [4, 3] : []))
    }
}

// MARK: - Detail

struct ResourceDetailView: View {
    @Environment(Monitor.self) private var monitor
    let kind: ResourceKind
    let onExpert: () -> Void

    var body: some View {
        let data = ResourceData(monitor: monitor)
        let snapshot = data.snapshot(kind)
        List {
            Section {
                VStack(spacing: 6) {
                    HStack {
                        Text(snapshot.axisText)
                        Spacer()
                        Text(snapshot.topText)
                    }
                    ResourceGraph(snapshot: snapshot)
                        .frame(height: 200)
                    HStack {
                        Text(snapshot.windowText)
                        Spacer()
                        Text("0")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .padding(.vertical, 6)
            } header: {
                if let chip = subtitle(data) {
                    Text(chip)
                }
            }

            Section {
                StatGrid(stats: stats(data))
                    .padding(.vertical, 6)
            }

            extra(data)

            Section {
                Button(action: onExpert) {
                    Label("Všechny hodnoty a jejich původ", systemImage: "list.bullet.rectangle")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(kind.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { PauseButton() }
        }
    }

    private func subtitle(_ data: ResourceData) -> String? {
        switch kind {
        case .cpu: return data.value("hardware", "soc")
        case .memory: return data.value("system", "ram").map { $0 + " RAM" }
        case .storage: return data.value("storage", "name")
        case .network: return data.value("network", "iface")
        case .battery: return nil
        }
    }

    /// Hlavní čísla ve dvou sloupcích. Řádky, které systém zrovna nedal, se vynechají.
    private func stats(_ data: ResourceData) -> [(String, String)] {
        let wanted: [(String, String, String)]
        switch kind {
        case .cpu:
            wanted = [("Využití", "system", "cpu"), ("Tato aplikace", "system", "appcpu"),
                      ("Jádra", "system", "cores"), ("Rozložení", "system", "layout"),
                      ("Teplota", "system", "thermal"), ("Doba běhu", "system", "uptime")]
        case .memory:
            wanted = [("Použito", "system", "used"), ("Celkem", "system", "ram"),
                      ("Komprimovaná", "system", "compressed"), ("Volná", "system", "free"),
                      ("Tlak", "system", "mempressure"), ("Tato aplikace", "system", "appmem")]
        case .storage:
            wanted = [("Obsazeno", "storage", "used"), ("Celkem", "storage", "total"),
                      ("Volné", "storage", "important"), ("Volné hned", "storage", "avail")]
        case .network:
            wanted = [("Příjem", "network", "rx"), ("Odesílání", "network", "tx"),
                      ("Stav", "network", "status"), ("Mobilní síť", "network", "rat"),
                      ("Drahé připojení", "network", "expensive"), ("Nízká data", "network", "constrained")]
        case .battery:
            wanted = [("Nabití", "battery", "level"), ("Stav", "battery", "state"),
                      ("Změna", "battery", "rate"), ("Odhad", "battery", "eta"),
                      ("Nízká spotřeba", "battery", "lpm")]
        }
        return wanted.compactMap { label, provider, id in
            data.value(provider, id).map { (label, $0) }
        }
    }

    @ViewBuilder
    private func extra(_ data: ResourceData) -> some View {
        switch kind {
        case .cpu:
            if let system = data.monitor.providers.compactMap({ $0 as? SystemProvider }).first,
               !system.perCoreHistory.isEmpty {
                Section("Jádra") {
                    CoreGrid(history: system.perCoreHistory)
                        .padding(.vertical, 6)
                }
            }
        case .memory:
            if let mem = data.monitor.providers.compactMap({ $0 as? SystemProvider }).first?.memory {
                Section("Složení") {
                    MemoryComposition(memory: mem)
                        .padding(.vertical, 6)
                }
            }
        default:
            EmptyView()
        }
    }
}

private struct StatGrid: View {
    let stats: [(String, String)]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                  alignment: .leading, spacing: 14) {
            ForEach(stats, id: \.0) { label, value in
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(value)
                        .font(.body.weight(.medium))
                        .monospacedDigit()
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Malý graf pro každé jádro, jako „logické procesory“ ve správci úloh.
private struct CoreGrid: View {
    let history: [[Sample]]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
            ForEach(history.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 3) {
                    ResourceGraph(snapshot: ResourceSnapshot(
                        kind: .cpu,
                        lines: [GraphLine(samples: history[index], color: ResourceKind.cpu.color)]),
                                  grid: (4, 3))
                        .frame(height: 44)
                    HStack {
                        Text("Jádro \(index + 1)")
                        Spacer()
                        Text(history[index].last.map { Fmt.percent($0.value, 0) } ?? "—")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
            }
        }
    }
}

/// Pruh složení paměti v jednom odstínu, jako „Složení paměti“ ve správci úloh.
private struct MemoryComposition: View {
    let memory: SystemProvider.MemorySnapshot

    private var parts: [(String, UInt64, Double)] {
        [("Pevně přidělená", memory.wired, 0.95),
         ("Aktivní", memory.active, 0.7),
         ("Komprimovaná", memory.compressed, 0.45),
         ("Neaktivní", memory.inactive, 0.22),
         ("Volná", memory.free, 0.08)]
    }

    var body: some View {
        let color = ResourceKind.memory.color
        let total = max(1, Double(parts.reduce(0) { $0 + $1.1 }))
        VStack(alignment: .leading, spacing: 12) {
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(parts, id: \.0) { _, bytes, shade in
                        Rectangle()
                            .fill(color.opacity(shade))
                            .frame(width: max(0, geo.size.width * Double(bytes) / total - 1))
                    }
                }
            }
            .frame(height: 28)
            .overlay(Rectangle().stroke(color.opacity(0.55), lineWidth: 1))

            ForEach(parts, id: \.0) { name, bytes, shade in
                HStack(spacing: 10) {
                    Rectangle()
                        .fill(color.opacity(shade))
                        .overlay(Rectangle().stroke(color.opacity(0.55), lineWidth: 0.5))
                        .frame(width: 12, height: 12)
                    Text(name)
                    Spacer()
                    Text(Fmt.bytes(Int64(bytes), memory: true))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
        }
    }
}
