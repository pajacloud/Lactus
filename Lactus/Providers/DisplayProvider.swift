import Observation
import QuartzCore
import UIKit

/// Displej a senzor přiblížení. Světelný senzor (lux) běžným aplikacím iOS nedává, jas čteme jen jako polohu posuvníku.
@Observable @MainActor
final class DisplayProvider: SensorProvider {
    let id = "display"
    let title = "Displej a přiblížení"
    let systemImage = "sun.max"
    private(set) var metrics: [Metric] = []

    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private let probe = DisplayLinkProbe()

    /// Sledování senzoru přiblížení zhasíná displej, když ho něco zakryje. Proto je vypínatelné.
    private(set) var proximityEnabled = false
    /// Měření frekvence si samo říká o snímky a drží displej na vyšší frekvenci. Proto je vypínatelné.
    private(set) var fpsEnabled = false
    private var running = false

    func setProximity(_ enabled: Bool) {
        proximityEnabled = enabled
        UIDevice.current.isProximityMonitoringEnabled = enabled
        refresh()
    }

    func setFPS(_ enabled: Bool) {
        fpsEnabled = enabled
        if enabled && running { probe.start() } else { probe.stop() }
        refresh()
    }

    var actions: [MetricAction] {
        [
            MetricAction(
                id: "proximity",
                title: "Sledovat senzor přiblížení (zhasíná displej)",
                systemImage: "hand.raised",
                kind: .toggle(isOn: { [weak self] in self?.proximityEnabled ?? false },
                              set: { [weak self] value in self?.setProximity(value) })
            ),
            MetricAction(
                id: "fps",
                title: "Měřit frekvenci přidělenou aplikaci",
                systemImage: "speedometer",
                kind: .toggle(isOn: { [weak self] in self?.fpsEnabled ?? false },
                              set: { [weak self] value in self?.setFPS(value) })
            ),
        ]
    }

    private var screen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen
    }

    func start() {
        running = true
        if fpsEnabled { probe.start() }
        UIDevice.current.isProximityMonitoringEnabled = proximityEnabled
        refresh()
        let names: [Notification.Name] = [
            UIScreen.brightnessDidChangeNotification,
            UIDevice.proximityStateDidChangeNotification,
            UIScreen.capturedDidChangeNotification,
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
        }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        running = false
        probe.stop()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        timer?.invalidate()
        timer = nil
        UIDevice.current.isProximityMonitoringEnabled = false
    }

    private func refresh() {
        var m: [Metric] = []

        if let screen {
            m.append(.available("brightness", "Jas displeje", Fmt.percent(Double(screen.brightness) * 100, 0),
                                source: "UIScreen.brightness",
                                info: "Poloha posuvníku jasu 0–100 %, včetně automatického jasu. Kolik je to nitů, iOS neřekne; při HDR obsahu a na slunci jde panel nad 100 % posuvníku."))
            let native = screen.nativeBounds
            m.append(.available("px", "Rozlišení panelu", "\(Int(native.width)) × \(Int(native.height)) px",
                                source: "UIScreen.nativeBounds"))
            let pts = screen.bounds
            m.append(.available("pt", "Logické rozlišení", "\(Int(pts.width)) × \(Int(pts.height)) pt @\(Fmt.num(screen.scale, 0))x",
                                source: "UIScreen.bounds / scale",
                                info: "Body (pt), se kterými počítá rozhraní. Číslo za @ říká, kolik pixelů na šířku i na výšku připadá na jeden bod."))
            m.append(.available("maxfps", "Max. obnovovací frekvence", "\(screen.maximumFramesPerSecond) Hz",
                                source: "UIScreen.maximumFramesPerSecond",
                                info: "Strop panelu. Skutečná frekvence se mění podle obsahu (ProMotion) a v režimu nízké spotřeby ji iOS omezí na 60 Hz."))
            if fpsEnabled, probe.measuredFPS > 0 {
                m.append(.derived("fps", "Frekvence přidělená aplikaci", Fmt.num(probe.measuredFPS, 0) + " Hz",
                                  note: "Z intervalů CADisplayLink za poslední půlsekundu",
                                  info: "Měření samo ovlivňuje to, co měří: CADisplayLink si o snímky říká, takže iOS displej nenechá zpomalit tak, jako když se obrazovka nehýbe. Proto je měření vypnuté, dokud ho nezapnete, a výsledek je spíš strop, který iOS aplikaci dovolí, než frekvence panelu v klidu."))
            }
            m.append(.available("gamut", "Barevný gamut", gamutText(screen.traitCollection.displayGamut),
                                source: "UITraitCollection.displayGamut"))
            m.append(.available("edr", "HDR headroom (aktuální / možný)",
                                "\(Fmt.num(screen.currentEDRHeadroom, 2))× / \(Fmt.num(screen.potentialEDRHeadroom, 2))×",
                                source: "UIScreen.currentEDRHeadroom",
                                info: "Kolikrát jasněji než bílá v běžném obsahu může displej teď ukázat HDR. Když je jas posuvníku vysoko, rezerva klesá."))
            m.append(.available("captured", "Zrcadlení / záznam obrazovky", screen.isCaptured ? "Ano" : "Ne",
                                source: "UIScreen.isCaptured",
                                info: "Jen ano nebo ne. Jestli jde o záznam, AirPlay nebo zrcadlení, iOS nerozliší."))
        } else {
            m.append(.unavailable("screen", "Údaje o displeji", "Scéna okna ještě není připojena."))
        }

        if proximityEnabled {
            m.append(.available("prox", "Senzor přiblížení", UIDevice.current.proximityState ? "Něco je blízko" : "Volno",
                                source: "UIDevice.proximityState",
                                info: "Jen blízko nebo volno, žádná vzdálenost. Když je senzor zakrytý, iOS zhasne displej sám, aplikace to neovlivní."))
        } else {
            m.append(.available("prox", "Senzor přiblížení", "vypnuto",
                                source: "UIDevice.isProximityMonitoringEnabled",
                                info: "Číst ho jde bez souhlasu, ale při zakrytí zhasíná displej. Proto ho Lactus zapne, až když ho zapnete přepínačem níže."))
        }

        m += [
            .needsEntitlement("lux", "Okolní osvětlení (lux)",
                              "Senzor v telefonu je, ale běžná aplikace k němu nemá přístup. SensorKit ho dává jen schváleným výzkumným studiím, a to se zpožděním 24 hodin.",
                              entitlement: "SensorKit"),
            .unavailable("truetone", "True Tone / Night Shift", "Bez veřejného API, jen v Ovládacím centru."),
            .unavailable("panelhz", "Skutečná frekvence panelu", "Jen odvozeně z CADisplayLink (přepínač výše)."),
            .unavailable("nits", "Jas v nitech, PWM", "Bez API; UIScreen.brightness je jen 0–100 % bez fyzikální jednotky."),
            .unavailable("paneltemp", "Teplota panelu", "Bez API."),
        ]

        metrics = m
    }

    private func gamutText(_ gamut: UIDisplayGamut) -> String {
        switch gamut {
        case .P3: return "Display P3"
        case .SRGB: return "sRGB"
        case .unspecified: return "Neurčeno"
        @unknown default: return "Neznámý"
        }
    }
}

/// Měří, jak často systém volá CADisplayLink. To je frekvence přidělená aplikaci, ne panelu.
@MainActor
final class DisplayLinkProbe: NSObject {
    private(set) var measuredFPS: Double = 0
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var frames = 0
    private var accumulated: CFTimeInterval = 0

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        lastTimestamp = 0
        frames = 0
        accumulated = 0
        measuredFPS = 0
    }

    @objc private func tick(_ link: CADisplayLink) {
        if lastTimestamp > 0 {
            accumulated += link.timestamp - lastTimestamp
            frames += 1
            if accumulated >= 0.5 {
                measuredFPS = Double(frames) / accumulated
                frames = 0
                accumulated = 0
            }
        }
        lastTimestamp = link.timestamp
    }
}
