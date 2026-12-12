import Foundation
import Observation

/// Úložiště přes URLResourceValues na vlastním kontejneru aplikace.
/// Hodnoty platí pro celý svazek, protože iPhone má jeden datový oddíl.
@Observable @MainActor
final class StorageProvider: SensorProvider {
    let id = "storage"
    let title = "Úložiště"
    let systemImage = "internaldrive"
    private(set) var metrics: [Metric] = []

    private var timer: Timer?
    /// Pro přehled: obsazeno a celkem v bajtech (stejný výpočet jako řádek Obsazeno).
    private(set) var usedBytes: Int64?
    private(set) var totalBytes: Int64?

    func start() {
        refresh()
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func refresh() {
        var m: [Metric] = []
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityForOpportunisticUsageKey,
            .volumeNameKey,
            .volumeSupportsFileCloningKey,
            .volumeIsEncryptedKey,
        ]

        do {
            let v = try url.resourceValues(forKeys: keys)
            if let total = v.volumeTotalCapacity, total > 0 {
                m.append(.available("total", "Celková kapacita", Fmt.bytes(Int64(total)),
                                    source: "volumeTotalCapacity",
                                    info: "Kapacita datového svazku, na kterém jsou aplikace a vaše data. Bývá o něco menší než číslo z krabice."))
                if let important = v.volumeAvailableCapacityForImportantUsage {
                    m.append(.available("important", "Volné (důležitá data)", Fmt.bytes(important),
                                        source: "volumeAvailableCapacityForImportantUsage",
                                        info: "Kolik místa by iOS uvolnil pro něco, co uživatel výslovně chce (fotka, stažení na ťuknutí). Počítá i s mezipamětí, kterou systém umí smazat."))
                    let used = max(0, Int64(total) - important)
                    usedBytes = used
                    totalBytes = Int64(total)
                    m.append(.derived("used", "Obsazeno",
                                      Fmt.bytes(used) + " (" + Fmt.percent(Double(used) / Double(total) * 100, 0) + ")",
                                      note: "celkem − volné pro důležitá data; smazatelná mezipaměť se nepočítá"))
                }
            }
            if let avail = v.volumeAvailableCapacity {
                m.append(.available("avail", "Volné hned teď", Fmt.bytes(Int64(avail)),
                                    source: "volumeAvailableCapacity",
                                    info: "Místo volné bez mazání čehokoli. Bývá menší než volné pro důležitá data, protože část místa drží mezipaměť."))
            }
            if let opp = v.volumeAvailableCapacityForOpportunisticUsage {
                m.append(.available("opp", "Volné (nepovinná data)", Fmt.bytes(opp),
                                    source: "volumeAvailableCapacityForOpportunisticUsage",
                                    info: "Kolik místa iOS dá věcem, které počkají (stahování na pozadí, předem načtený obsah)."))
            }
            if let name = v.volumeName {
                m.append(.available("name", "Název svazku", name, source: "volumeName"))
            }
            if let clone = v.volumeSupportsFileCloning {
                m.append(.available("apfs", "Klonování souborů (APFS)", clone ? "Ano" : "Ne",
                                    source: "volumeSupportsFileCloning"))
            }
            if let enc = v.volumeIsEncrypted {
                m.append(.available("enc", "Šifrovaný svazek", enc ? "Ano" : "Ne", source: "volumeIsEncrypted"))
            }
        } catch {
            m.append(.unavailable("err", "Údaje o svazku", "resourceValues selhalo: \(error.localizedDescription)"))
        }

        m += [
            .unavailable("breakdown", "Rozpis podle aplikací a kategorií",
                         "Sandbox: aplikace vidí jen vlastní kontejner. Rozpis je jen v Nastavení › Obecné › Úložiště."),
            .unavailable("health", "Zdraví NAND / počet přepisů", "Bez veřejného API."),
            .declined("speed", "Rychlost čtení a zápisu",
                      "API přímo není, šlo by to změřit zápisem vlastního velkého souboru. Lactus to nedělá, protože by tím úložiště zbytečně opotřebovával."),
            .unavailable("vendor", "Výrobce a model paměti", "Bez veřejného API."),
        ]

        metrics = m
    }
}
