import CoreTelephony
import Darwin
import Foundation
import Network
import NetworkExtension
import Observation

/// Síť: NWPathMonitor, CoreTelephony a getifaddrs. SSID chce entitlement, síla signálu a operátor jsou mimo dosah.
@Observable @MainActor
final class NetworkProvider: SensorProvider {
    let id = "network"
    let title = "Síť"
    let systemImage = "antenna.radiowaves.left.and.right"
    private(set) var metrics: [Metric] = []
    private(set) var series: [MetricSeries] = []

    /// Přenos dat všech aplikací dohromady v bajtech za sekundu (čítače rozhraní z getifaddrs).
    private(set) var rxRate: Double?
    private(set) var txRate: Double?
    private(set) var rxHistory: [Sample] = []
    private(set) var txHistory: [Sample] = []
    private var counters: [String: (rx: UInt32, tx: UInt32)] = [:]
    private var countersDate: Date?

    private var monitor: NWPathMonitor?
    private var path: Network.NWPath?
    private let telephony = CTTelephonyNetworkInfo()
    private let cellularData = CTCellularData()
    private var timer: Timer?
    private var ratObserver: NSObjectProtocol?
    private var wifiNetwork: NEHotspotNetwork?
    private var wifiChecked = false

    func start() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in
                self?.path = path
                self?.wifiChecked = false // jiná síť: zkusit Wi‑Fi údaje znovu
                self?.refresh()
            }
        }
        monitor.start(queue: DispatchQueue(label: "cloud.paja.lactus.network"))
        self.monitor = monitor

        // Přepnutí 5G ↔ LTE hlásí tahle notifikace hned, ne až příští tik časovače.
        ratObserver = NotificationCenter.default.addObserver(
            forName: .CTServiceRadioAccessTechnologyDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }

        // 1 s kvůli přenosu dat; ostatní údaje jsou levné na přečtení.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        if let ratObserver { NotificationCenter.default.removeObserver(ratObserver) }
        ratObserver = nil
        timer?.invalidate()
        timer = nil
        counters = [:]
        countersDate = nil
        rxRate = nil
        txRate = nil
    }

    private func refresh() {
        sampleThroughput()
        var m: [Metric] = []

        let rateNote = "Rozdíl čítačů bajtů rozhraní (getifaddrs, if_data) za poslední sekundu"
        let rateInfo = "Součet Wi‑Fi (en*) a mobilních dat (pdp_ip*) za všechny aplikace dohromady. Kolik z toho patří které aplikaci, iOS neřekne. Čítače jsou 32bitové a po 4 GB přetečou; Lactus to dopočítá."
        if let rxRate, let txRate {
            m.append(.derived("rx", "Příjem", Fmt.rate(rxRate), note: rateNote, info: rateInfo))
            m.append(.derived("tx", "Odesílání", Fmt.rate(txRate), note: rateNote, info: rateInfo))
        } else {
            m.append(.derived("rx", "Příjem a odesílání", "měří se…", note: "Potřebuje dva vzorky čítačů v odstupu 1 s"))
        }

        if let path {
            m.append(.available("status", "Stav připojení", statusText(path.status), source: "NWPath.status"))
            let used = path.availableInterfaces.filter { path.usesInterfaceType($0.type) }
            let primary = used.first ?? path.availableInterfaces.first
            if let primary {
                m.append(.available("iface", "Primární rozhraní", "\(typeText(primary.type)) (\(primary.name))",
                                    source: "NWPath.availableInterfaces"))
            }
            m.append(.available("all", "Dostupná rozhraní",
                                path.availableInterfaces.map { "\($0.name) · \(typeText($0.type))" }.joined(separator: "\n"),
                                source: "NWPath.availableInterfaces"))
            m.append(.available("expensive", "Drahé připojení (data / hotspot)", path.isExpensive ? "Ano" : "Ne",
                                source: "NWPath.isExpensive",
                                info: "iOS takhle označí mobilní data a Wi‑Fi z hotspotu jiného telefonu. Kolik dat zbývá v tarifu, aplikace nezjistí."))
            m.append(.available("constrained", "Režim nízkých dat", path.isConstrained ? "Ano" : "Ne",
                                source: "NWPath.isConstrained",
                                info: "Zapíná se v Nastavení u konkrétní Wi‑Fi nebo u mobilních dat. Aplikace by pak měly šetřit."))
            var stack: [String] = []
            if path.supportsIPv4 { stack.append("IPv4") }
            if path.supportsIPv6 { stack.append("IPv6") }
            if path.supportsDNS { stack.append("DNS") }
            m.append(.available("stack", "Podporuje", stack.isEmpty ? "nic" : stack.joined(separator: ", "),
                                source: "NWPath.supportsIPv4/IPv6/DNS"))
            if !path.gateways.isEmpty {
                m.append(.available("gw", "Brány", path.gateways.map { "\($0)" }.joined(separator: "\n"),
                                    source: "NWPath.gateways"))
            }
            if path.status != .satisfied {
                m.append(.available("reason", "Důvod nedostupnosti", unsatisfiedText(path.unsatisfiedReason),
                                    source: "NWPath.unsatisfiedReason"))
            }
        } else {
            m.append(.derived("status", "Stav připojení", "čeká na NWPathMonitor…", note: "První aktualizace cesty ještě nepřišla"))
        }

        let addresses = localAddresses()
        if !addresses.isEmpty {
            m.append(.available("ip", "Lokální IP adresy",
                                addresses.map { "\($0.interface): \($0.address)" }.joined(separator: "\n"),
                                source: "getifaddrs",
                                info: "Adresy přidělené přímo telefonu (en0 = Wi‑Fi, pdp_ip = mobilní data, utun a ipsec = VPN). Veřejnou IP by Lactus musel zjistit dotazem na internet, a to nedělá. Lokální adresy IPv6 (fe80::) skrývá."))
        }

        // Mobilní síť
        if let rats = telephony.serviceCurrentRadioAccessTechnology, !rats.isEmpty {
            let text = rats.map { key, value in
                let marker = key == telephony.dataServiceIdentifier ? " (data)" : ""
                return ratText(value) + marker
            }.joined(separator: "\n")
            m.append(.available("rat", "Mobilní technologie", text, source: "CTTelephonyNetworkInfo.serviceCurrentRadioAccessTechnology"))
        } else {
            m.append(.unsupported("rat", "Mobilní technologie", "Žádná aktivní mobilní služba (bez SIM nebo simulátor)."))
        }
        m.append(.available("celldata", "Mobilní data pro tuto aplikaci", cellularStateText(cellularData.restrictedState),
                            source: "CTCellularData.restrictedState",
                            info: "Jestli má Lactus v Nastavení povolená mobilní data. Hned po spuštění může iOS hlásit „Neznámo“, než stav zjistí."))

        let providers = telephony.serviceSubscriberCellularProviders ?? [:]
        let carrierNames = providers.values.compactMap { $0.carrierName }.filter { $0 != "--" && !$0.isEmpty }
        if carrierNames.isEmpty {
            m.append(.unavailable("carrier", "Operátor", "CTCarrier od iOS 16.4 vrací jen „--“; název operátora už aplikace nedostanou."))
        } else {
            m.append(.available("carrier", "Operátor", carrierNames.joined(separator: ", "), source: "CTCarrier.carrierName"))
        }

        // Wi‑Fi: bez entitlementu vrací nil, což poctivě ukážeme.
        if !wifiChecked {
            wifiChecked = true
            NEHotspotNetwork.fetchCurrent { [weak self] network in
                Task { @MainActor [weak self] in
                    self?.wifiNetwork = network
                    self?.refresh()
                }
            }
        }
        if let wifi = wifiNetwork {
            m.append(.available("ssid", "Wi‑Fi SSID", wifi.ssid, source: "NEHotspotNetwork.fetchCurrent",
                                access: .entitlement("Access Wi‑Fi Information")))
            m.append(.available("bssid", "Wi‑Fi BSSID", wifi.bssid, source: "NEHotspotNetwork",
                                access: .entitlement("Access Wi‑Fi Information")))
            m.append(.available("secure", "Zabezpečení Wi‑Fi", securityText(wifi.securityType), source: "NEHotspotNetwork.securityType",
                                access: .entitlement("Access Wi‑Fi Information")))
        } else {
            m.append(.needsEntitlement("ssid", "Wi‑Fi SSID, BSSID a zabezpečení",
                                       "NEHotspotNetwork.fetchCurrent je vrátí jen aplikaci s entitlementem Access Wi‑Fi Information, která má navíc souhlas s polohou. Lactus entitlement nemá, proto dostane nil.",
                                       entitlement: "Access Wi‑Fi Information",
                                       info: "Souhlas s polohou je tu proto, že název Wi‑Fi prozradí, kde jste. Jiná cesta k SSID (CNCopyCurrentNetworkInfo) je zastaralá a podléhá stejným pravidlům."))
        }
        m.append(.needsEntitlement("rssi", "Síla signálu Wi‑Fi",
                                   "fetchCurrent sílu signálu nevyplňuje, vždy vrací 0. Skutečnou hodnotu dostane jen aplikace typu hotspot helper se zvláštním entitlementem, a i ta jen relativně 0 až 1, ne v dBm.",
                                   entitlement: "Hotspot Helper"))

        m += [
            .unavailable("cellsignal", "Síla mobilního signálu (dBm, čárky)", "Bez veřejného API."),
            .unavailable("cellid", "Cell ID, TAC, pásmo LTE/NR", "Bez veřejného API."),
            .unavailable("wifiphy", "Kanál, pásmo, rychlost linky Wi‑Fi", "Bez veřejného API."),
            .unavailable("imei", "IMEI, ICCID, telefonní číslo", "Zablokováno kvůli soukromí."),
            .unavailable("usage", "Spotřeba dat podle aplikací", "Sandbox; aplikace vidí jen vlastní přenosy."),
        ]

        metrics = m
        series = [
            MetricSeries(id: "rx", name: "Příjem", unit: "B/s", samples: rxHistory),
            MetricSeries(id: "tx", name: "Odesílání", unit: "B/s", samples: txHistory),
        ].filter { $0.samples.count >= 2 }
    }

    // MARK: - Pomocné

    /// Čte čítače bajtů rozhraní. Vzorek bere jen po aspoň 0,8 s, aby rychlost nebyla zašuměná
    /// mimořádnými obnoveními (změna sítě, přepnutí 5G ↔ LTE).
    private func sampleThroughput() {
        let now = Date()
        if let countersDate, now.timeIntervalSince(countersDate) < 0.8 { return }

        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return }
        defer { freeifaddrs(ifaddr) }

        var current: [String: (rx: UInt32, tx: UInt32)] = [:]
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let addr = ptr.pointee.ifa_addr, Int32(addr.pointee.sa_family) == AF_LINK,
                  let data = ptr.pointee.ifa_data else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") else { continue }
            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            current[name] = (stats.ifi_ibytes, stats.ifi_obytes)
        }

        if let countersDate {
            let dt = now.timeIntervalSince(countersDate)
            var rx: UInt64 = 0
            var tx: UInt64 = 0
            for (name, value) in current {
                guard let old = counters[name] else { continue }
                rx += UInt64(value.rx &- old.rx) // &- dopočítá přetečení 32bitového čítače
                tx += UInt64(value.tx &- old.tx)
            }
            rxRate = Double(rx) / dt
            txRate = Double(tx) / dt
            rxHistory.append(Sample(date: now, value: Double(rx) / dt))
            txHistory.append(Sample(date: now, value: Double(tx) / dt))
            if rxHistory.count > 120 { rxHistory.removeFirst(rxHistory.count - 120) }
            if txHistory.count > 120 { txHistory.removeFirst(txHistory.count - 120) }
        }
        counters = current
        countersDate = now
    }

    private struct Address {
        let interface: String
        let address: String
    }

    private func localAddresses() -> [Address] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var result: [Address] = []
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let addr = ptr.pointee.ifa_addr else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") || name.hasPrefix("utun") || name.hasPrefix("ipsec") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            guard rc == 0 else { continue }
            let text = CStrings.string(host)
            if family == AF_INET6, text.hasPrefix("fe80") { continue } // link-local šum
            result.append(Address(interface: name, address: text))
        }
        return result.sorted { $0.interface < $1.interface }
    }

    private func statusText(_ s: Network.NWPath.Status) -> String {
        switch s {
        case .satisfied: return "Připojeno"
        case .unsatisfied: return "Bez připojení"
        case .requiresConnection: return "Vyžaduje připojení (např. VPN na vyžádání)"
        @unknown default: return "Neznámý"
        }
    }

    private func typeText(_ t: NWInterface.InterfaceType) -> String {
        switch t {
        case .wifi: return "Wi‑Fi"
        case .cellular: return "Mobilní"
        case .wiredEthernet: return "Ethernet"
        case .loopback: return "Loopback"
        case .other: return "Jiné / VPN"
        @unknown default: return "Neznámé"
        }
    }

    private func unsatisfiedText(_ r: Network.NWPath.UnsatisfiedReason) -> String {
        switch r {
        case .notAvailable: return "Síť není dostupná"
        case .cellularDenied: return "Mobilní data zakázána"
        case .wifiDenied: return "Wi‑Fi zakázána"
        case .localNetworkDenied: return "Lokální síť zakázána"
        case .vpnInactive: return "VPN neaktivní"
        @unknown default: return "Neznámý"
        }
    }

    private func ratText(_ rat: String) -> String {
        switch rat {
        case CTRadioAccessTechnologyNR: return "5G (SA)"
        case CTRadioAccessTechnologyNRNSA: return "5G (NSA)"
        case CTRadioAccessTechnologyLTE: return "LTE (4G)"
        case CTRadioAccessTechnologyWCDMA, CTRadioAccessTechnologyHSDPA, CTRadioAccessTechnologyHSUPA: return "3G (UMTS/HSPA)"
        case CTRadioAccessTechnologyEdge: return "EDGE (2G)"
        case CTRadioAccessTechnologyGPRS: return "GPRS (2G)"
        case CTRadioAccessTechnologyCDMA1x, CTRadioAccessTechnologyCDMAEVDORev0,
             CTRadioAccessTechnologyCDMAEVDORevA, CTRadioAccessTechnologyCDMAEVDORevB, CTRadioAccessTechnologyeHRPD:
            return "CDMA"
        default: return rat
        }
    }

    private func cellularStateText(_ s: CTCellularDataRestrictedState) -> String {
        switch s {
        case .restricted: return "Zakázána"
        case .notRestricted: return "Povolena"
        case .restrictedStateUnknown: return "Neznámo"
        @unknown default: return "Neznámo"
        }
    }

    private func securityText(_ s: NEHotspotNetworkSecurityType) -> String {
        switch s {
        case .open: return "Otevřená"
        case .WEP: return "WEP"
        case .personal: return "WPA/WPA2/WPA3 Personal"
        case .enterprise: return "Enterprise"
        case .unknown: return "Neznámé"
        @unknown default: return "Neznámé"
        }
    }
}
