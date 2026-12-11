import AVFAudio
import Foundation
import Observation

/// Zvuková cesta přes AVAudioSession. Lactus nikdy nenahrává, takže hladinu mikrofonu záměrně nečte.
@Observable @MainActor
final class AudioProvider: SensorProvider {
    let id = "audio"
    let title = "Zvuk"
    let systemImage = "speaker.wave.2"
    private(set) var metrics: [Metric] = []

    private let session = AVAudioSession.sharedInstance()
    private var volumeObservation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var activationError: String?

    func start() {
        do {
            // .ambient se se zvukem jiných aplikací mísí sám, volba .mixWithOthers k němu nepatří.
            try session.setCategory(.ambient, mode: .default, options: [])
            try session.setActive(true)
            activationError = nil
        } catch {
            activationError = error.localizedDescription
        }
        volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        let names: [Notification.Name] = [
            AVAudioSession.routeChangeNotification,
            AVAudioSession.silenceSecondaryAudioHintNotification,
            AVAudioSession.interruptionNotification,
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
        }
        refresh()
    }

    func stop() {
        volumeObservation = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        try? session.setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func refresh() {
        var m: [Metric] = []

        m.append(.available("volume", "Hlasitost výstupu", Fmt.percent(Double(session.outputVolume) * 100, 0),
                            source: "AVAudioSession.outputVolume",
                            info: "Poloha systémového posuvníku hlasitosti (0–100 %), ne hlasitost v decibelech. Každý výstup (reproduktor, sluchátka) si pamatuje vlastní hodnotu."))

        let outputs = session.currentRoute.outputs
        m.append(.available("outputs", "Výstup",
                            outputs.isEmpty ? "žádný" : outputs.map { "\($0.portName) (\(portText($0.portType)))" }.joined(separator: "\n"),
                            source: "AVAudioSession.currentRoute.outputs"))
        let inputs = session.currentRoute.inputs
        if !inputs.isEmpty {
            m.append(.available("inputs", "Aktivní vstup",
                                inputs.map { "\($0.portName) (\(portText($0.portType)))" }.joined(separator: "\n"),
                                source: "AVAudioSession.currentRoute.inputs"))
        }
        if let available = session.availableInputs, !available.isEmpty {
            m.append(.available("availinputs", "Dostupné mikrofony",
                                available.map { "\($0.portName) (\(portText($0.portType)))" }.joined(separator: "\n"),
                                source: "AVAudioSession.availableInputs",
                                info: "Seznam vstupů, které by šly použít. Číst ho jde bez souhlasu, protože z mikrofonu nic nenahrává."))
        }
        m.append(.available("other", "Hraje jiná aplikace", session.isOtherAudioPlaying ? "Ano" : "Ne",
                            source: "AVAudioSession.isOtherAudioPlaying",
                            info: "Jen ano nebo ne. Která aplikace hraje a co, iOS neřekne."))
        m.append(.available("sr", "Vzorkovací frekvence", Fmt.num(session.sampleRate, 0) + " Hz",
                            source: "AVAudioSession.sampleRate",
                            info: "Frekvence, na které teď běží zvuková cesta. Mění se podle výstupu (reproduktor, Bluetooth, USB)."))
        var latency = "\(Fmt.num(session.outputLatency * 1000, 1)) ms"
        if !inputs.isEmpty { latency += " / vstup \(Fmt.num(session.inputLatency * 1000, 1)) ms" }
        m.append(.available("latency", "Latence výstupu", latency,
                            source: "AVAudioSession.outputLatency",
                            info: "Zpoždění, které hlásí ovladač zvuku. U Bluetooth sluchátek bývá výrazně vyšší než u reproduktoru. Lactus nahrávací kategorii nepoužívá, takže vstupní latenci ukáže jen tehdy, když je nějaký vstup aktivní."))
        m.append(.available("buffer", "I/O buffer", Fmt.num(session.ioBufferDuration * 1000, 1) + " ms",
                            source: "AVAudioSession.ioBufferDuration"))
        m.append(.available("channels", "Kanály výstupu", "\(session.outputNumberOfChannels) (max \(session.maximumOutputNumberOfChannels))",
                            source: "AVAudioSession.outputNumberOfChannels"))
        m.append(.available("micperm", "Oprávnění k mikrofonu", recordPermissionText(AVAudioApplication.shared.recordPermission),
                            source: "AVAudioApplication.recordPermission",
                            info: "Stav se dá přečíst bez ptaní. Lactus o mikrofon nikdy nežádá, takže tu skoro vždy bude „Nežádáno“."))
        if let err = activationError {
            m.append(.derived("err", "Aktivace relace", "selhala", note: err))
        }

        m += [
            .declined("miclevel", "Hladina mikrofonu (dB)",
                      "Jde přes záznam se souhlasem k mikrofonu (AVAudioRecorder, AVAudioEngine). Lactus ale záměrně nic nenahrává."),
            .unavailable("hpbattery", "Baterie sluchátek", "Bez veřejného API; ukazuje ji jen systém (widget Baterie, Nastavení › Bluetooth)."),
            .declined("spl", "Hlasitost ve sluchátkách v dB SPL",
                      "Živě ji iOS nedává. Uložené vzorky (sluchátka, okolí) jsou ve Zdraví a šly by číst přes HealthKit se souhlasem. Lactus HealthKit nepoužívá."),
            .unavailable("spktemp", "Teplota reproduktoru", "Bez API."),
        ]

        metrics = m
    }

    private func portText(_ type: AVAudioSession.Port) -> String {
        switch type {
        case .builtInSpeaker: return "vestavěný reproduktor"
        case .builtInReceiver: return "sluchátko telefonu"
        case .builtInMic: return "vestavěný mikrofon"
        case .headphones: return "sluchátka"
        case .headsetMic: return "mikrofon sluchátek"
        case .bluetoothA2DP: return "Bluetooth A2DP"
        case .bluetoothHFP: return "Bluetooth HFP"
        case .bluetoothLE: return "Bluetooth LE"
        case .airPlay: return "AirPlay"
        case .carAudio: return "CarPlay"
        case .usbAudio: return "USB audio"
        case .HDMI: return "HDMI"
        case .lineOut: return "linkový výstup"
        case .lineIn: return "linkový vstup"
        default: return type.rawValue
        }
    }

    private func recordPermissionText(_ p: AVAudioApplication.recordPermission) -> String {
        switch p {
        case .granted: return "Uděleno (nepoužíváme)"
        case .denied: return "Odepřeno"
        case .undetermined: return "Nežádáno"
        @unknown default: return "Neznámé"
        }
    }
}
