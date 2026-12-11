import Foundation

/// Původ každé hodnoty na obrazovce. Každá položka má přesně jeden z těchto stavů,
/// aby bylo vždy jasné, co je skutečně přečtené ze systému a co ne.
enum MetricStatus: Equatable {
    /// Přečteno přímo z veřejného API iOS.
    case available(String)
    /// Spočítáno aplikací z dostupných dat. `note` říká jak.
    case derived(String, note: String)
    /// Hodnota existuje, ale vyžaduje souhlas uživatele, který zatím není.
    case permissionNeeded(reason: String)
    /// Toto zařízení hodnotu nemá.
    case unsupported(reason: String)
    /// Lactus hodnotu neukazuje. Proč, říká `Metric.access`
    /// (iOS ji nedává, chce entitlement, nebo ji Lactus záměrně nepoužívá).
    case unavailable(reason: String)
}

struct Metric: Identifiable, Equatable {
    let id: String
    let name: String
    let status: MetricStatus
    /// Co hodnota potřebuje, aby ji aplikace dostala. Určuje barvu řádku.
    var access: Access = .open
    /// Název API, ze kterého hodnota pochází (drobně pod názvem).
    var source: String? = nil
    /// Nuance pro list „i“: zaokrouhlení, jednotky, výjimky, co systém zamlčí.
    var info: String? = nil

    /// Položky mimo dosah: systém je nedává, zařízení je nemá, nebo je Lactus nepoužívá.
    var isGray: Bool {
        switch status {
        case .unavailable, .unsupported: return true
        default: return false
        }
    }

    var reason: String? {
        switch status {
        case .unavailable(let r), .unsupported(let r), .permissionNeeded(let r): return r
        case .derived(_, let note): return note
        case .available: return nil
        }
    }

    var value: String? {
        switch status {
        case .available(let v), .derived(let v, _): return v
        default: return nil
        }
    }

    var isDerived: Bool {
        if case .derived = status { return true }
        return false
    }
}

extension Metric {
    static func available(_ id: String, _ name: String, _ value: String, source: String? = nil,
                          access: Access = .open, info: String? = nil) -> Metric {
        Metric(id: id, name: name, status: .available(value), access: access, source: source, info: info)
    }

    static func derived(_ id: String, _ name: String, _ value: String, note: String,
                        access: Access = .open, info: String? = nil) -> Metric {
        Metric(id: id, name: name, status: .derived(value, note: note), access: access, info: info)
    }

    static func permission(_ id: String, _ name: String, _ reason: String, consent: Consent,
                           info: String? = nil) -> Metric {
        Metric(id: id, name: name, status: .permissionNeeded(reason: reason), access: .consent(consent), info: info)
    }

    static func unsupported(_ id: String, _ name: String, _ reason: String) -> Metric {
        Metric(id: id, name: name, status: .unsupported(reason: reason), access: .hardware)
    }

    /// iOS hodnotu aplikacím nedává žádným veřejným API.
    static func unavailable(_ id: String, _ name: String, _ reason: String, info: String? = nil) -> Metric {
        Metric(id: id, name: name, status: .unavailable(reason: reason), access: .closed, info: info)
    }

    /// API existuje, ale funguje jen s entitlementem, který Apple přiděluje na žádost.
    static func needsEntitlement(_ id: String, _ name: String, _ reason: String, entitlement: String,
                                 info: String? = nil) -> Metric {
        Metric(id: id, name: name, status: .unavailable(reason: reason), access: .entitlement(entitlement), info: info)
    }

    /// API existuje, Lactus ho ale záměrně nepoužívá.
    static func declined(_ id: String, _ name: String, _ reason: String, info: String? = nil) -> Metric {
        Metric(id: id, name: name, status: .unavailable(reason: reason), access: .declined, info: info)
    }
}

/// Jeden vzorek časové řady (pro malé grafy).
struct Sample: Identifiable, Equatable {
    var id: Date { date }
    let date: Date
    let value: Double
}

struct MetricSeries: Identifiable {
    let id: String
    let name: String
    let unit: String
    let samples: [Sample]
    var range: ClosedRange<Double>? = nil
}

/// Akce v sekci (tlačítko pro oprávnění, přepínač senzoru).
struct MetricAction: Identifiable {
    enum Kind {
        // Closury vznikají v @MainActor poskytovatelích a volá je jen UI na hlavním vlákně.
        case button(() -> Void)
        case toggle(isOn: () -> Bool, set: (Bool) -> Void)
    }

    let id: String
    let title: String
    let systemImage: String
    let kind: Kind
}
