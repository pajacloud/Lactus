import Observation
import UIKit

/// Baterie. iOS veřejně dává jen úroveň (od iOS 17 zaokrouhlenou na 5 %), stav nabíjení
/// a režim nízké spotřeby. Vše ostatní (zdraví, cykly, teplota, napětí, proud) je mimo dosah.
@Observable @MainActor
final class BatteryProvider: SensorProvider {
    let id = "battery"
    let title = "Baterie"
    let systemImage = "battery.75percent"
    private(set) var metrics: [Metric] = []
    private(set) var series: [MetricSeries] = []

    private var history: [Sample] = []
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?

    /// Skoky úrovně viděné za běhu, jen ve stejném stavu nabíjení. Čas skoku je skutečný okamžik změny,
    /// první čtení po spuštění sem nepatří (úroveň na něm mohla stát už dlouho).
    private var steps: [Sample] = []
    private var lastLevel: Double?
    private var lastCharging: Bool?

    func start() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        // Po pauze nevíme, kdy přesně se úroveň změnila, proto se výpočet rychlosti začíná znovu.
        steps = []
        lastLevel = nil
        lastCharging = nil
        refresh()
        let names: [Notification.Name] = [
            UIDevice.batteryLevelDidChangeNotification,
            UIDevice.batteryStateDidChangeNotification,
            .NSProcessInfoPowerStateDidChange,
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
        }
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        timer?.invalidate()
        timer = nil
        UIDevice.current.isBatteryMonitoringEnabled = false
    }

    private func refresh() {
        let device = UIDevice.current
        let level = device.batteryLevel
        let now = Date()

        if level >= 0 {
            let percent = (Double(level) * 100).rounded()
            if history.last?.value != percent || history.isEmpty {
                history.append(Sample(date: now, value: percent))
            }
            if history.count > 720 { history.removeFirst(history.count - 720) }
            trackSteps(percent: percent, state: device.batteryState, now: now)
        }

        var m: [Metric] = []

        if level >= 0 {
            m.append(.available("level", "Úroveň nabití", Fmt.percent(Double(level) * 100, 0),
                                source: "UIDevice.batteryLevel",
                                info: "Od iOS 17 iOS úroveň pro aplikace záměrně zaokrouhluje na násobky 5 %. Ikona ve stavovém řádku ukazuje přesnější číslo, aplikace ho nedostanou. Lactus proto ukáže třeba 80 %, i když telefon hlásí 83 %."))
        } else {
            m.append(.unsupported("level", "Úroveň nabití", "UIDevice.batteryLevel vrací −1 (simulátor nebo sledování vypnuto)."))
        }

        m.append(.available("state", "Stav", stateText(device.batteryState), source: "UIDevice.batteryState",
                            info: "iOS rozlišuje jen čtyři stavy: odpojeno, nabíjí se, nabito a neznámý. Jestli nabíjí rychle, pomalu nebo bezdrátově, aplikace nepozná."))
        m.append(.available("lpm", "Režim nízké spotřeby",
                            ProcessInfo.processInfo.isLowPowerModeEnabled ? "Zapnuto" : "Vypnuto",
                            source: "ProcessInfo.isLowPowerModeEnabled",
                            info: "V režimu nízké spotřeby iOS mimo jiné omezí obnovovací frekvenci displeje na 60 Hz a zpomalí procesor. Lactus jen čte, jestli je zapnutý."))

        let stepNote = "(poslední skok − první skok) ÷ čas mezi nimi. Jen ze skoků po 5 % viděných za běhu Lactusu, bez změny nabíjení."
        if let rate = ratePerHour() {
            m.append(.derived("rate", "Rychlost změny", "\(Fmt.signed(rate, 1)) %/h", note: stepNote,
                              info: "Protože iOS dává úroveň jen po 5 %, je to hrubý odhad. Zpřesňuje se s každým dalším skokem. Po připojení nebo odpojení nabíječky se počítá znovu od nuly, stejně jako po pozastavení měření."))
            if level >= 0, abs(rate) > 0.05 {
                let percent = Double(level) * 100
                let hours = rate < 0 ? percent / -rate : (100 - percent) / rate
                let label = rate < 0 ? "Odhad do vybití" : "Odhad do nabití"
                m.append(.derived("eta", label, Fmt.duration(hours * 3600),
                                  note: "Lineární prodloužení rychlosti změny; systém žádný odhad nedává",
                                  info: "Úroveň je zaokrouhlená na 5 %, takže skutečný zbytek se může lišit až o 5 % kapacity. Nabíjení navíc ke konci zpomaluje, odhad do nabití proto vychází spíš krátký."))
            }
        } else {
            m.append(.derived("rate", "Rychlost změny", "—",
                              note: "Čeká na 2 skoky úrovně (po 5 %) bez změny nabíjení, aspoň 10 min od sebe",
                              info: "Při běžném používání to trvá desítky minut. Výpočet běží jen, když je Lactus otevřený."))
        }

        m += [
            .unavailable("health", "Zdraví baterie (max. kapacita)",
                         "Bez veřejného API. Apple ho ukazuje jen v Nastavení › Baterie."),
            .unavailable("cycles", "Počet nabíjecích cyklů",
                         "Bez veřejného API. Novější iPhony ho ukazují jen v Nastavení."),
            .unavailable("temp", "Teplota baterie",
                         "iOS dává jen slovní stupeň zahřívání (ProcessInfo.thermalState, viz Systém), ne °C."),
            .unavailable("voltage", "Napětí (V)",
                         "IOKit / IOPMPowerSource je na iOS privátní a App Store ho nepovoluje."),
            .unavailable("current", "Proud (mA)", "Stejný důvod: privátní IOKit."),
            .unavailable("capacity", "Kapacita (mAh)", "Stejný důvod: privátní IOKit."),
            .unavailable("wattage", "Výkon nabíječky (W)",
                         "Systém rozlišuje jen „nabíjí se / nenabíjí“, ne wattáž ani typ nabíječky."),
            .unavailable("limit", "Limit nabíjení (80 % atd.)",
                         "Jen v Nastavení › Baterie; aplikace ho nemůže číst ani měnit."),
            .unavailable("optimized", "Optimalizované nabíjení",
                         "Bez API; viditelné jen v Nastavení."),
        ]

        metrics = m
        series = [MetricSeries(id: "level", name: "Úroveň nabití", unit: "%", samples: history, range: 0...100)]
    }

    private func trackSteps(percent: Double, state: UIDevice.BatteryState, now: Date) {
        let charging = state == .charging || state == .full
        if state == .unknown || charging != lastCharging {
            // Jiný stav nabíjení: staré skoky do nového sklonu nepatří.
            steps = []
            lastCharging = state == .unknown ? nil : charging
            lastLevel = percent
            return
        }
        if let lastLevel, percent != lastLevel {
            steps.append(Sample(date: now, value: percent))
            if steps.count > 50 { steps.removeFirst(steps.count - 50) }
        }
        lastLevel = percent
    }

    private func ratePerHour() -> Double? {
        guard steps.count >= 2, let first = steps.first, let last = steps.last else { return nil }
        let seconds = last.date.timeIntervalSince(first.date)
        guard seconds >= 600 else { return nil }
        return (last.value - first.value) / (seconds / 3600)
    }

    private func stateText(_ state: UIDevice.BatteryState) -> String {
        switch state {
        case .unplugged: return "Odpojeno, vybíjí se"
        case .charging: return "Nabíjí se"
        case .full: return "Nabito"
        case .unknown: return "Neznámý"
        @unknown default: return "Neznámý"
        }
    }
}
