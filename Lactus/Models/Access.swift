import CoreLocation
import CoreMotion
import Foundation

/// Co hodnota potřebuje, aby ji aplikace vůbec dostala. Podle toho má řádek barvu.
/// Barva se neřídí tím, jestli souhlas už je, ale tím, na čem hodnota stojí:
/// po udělení souhlasu zůstane řádek oranžový, jen místo výzvy ukáže číslo.
enum Access: Equatable {
    /// Veřejné API bez souhlasu a bez zvláštních oprávnění.
    case open
    /// Veřejné API, které iOS pustí až po souhlasu uživatele.
    case consent(Consent)
    /// API existuje, ale funguje jen s entitlementem, který Apple přiděluje na žádost.
    case entitlement(String)
    /// API existuje, Lactus ho ale záměrně nepoužívá.
    case declined
    /// iOS hodnotu aplikacím nedává žádným veřejným API.
    case closed
    /// Toto zařízení hodnotu nemá.
    case hardware

    var kind: AccessKind {
        switch self {
        case .open: return .open
        case .consent: return .consent
        case .entitlement: return .entitlement
        case .declined: return .declined
        case .closed: return .closed
        case .hardware: return .hardware
        }
    }

    var title: String {
        switch self {
        case .consent(let c): return "Se souhlasem: \(c.title)"
        default: return kind.title
        }
    }

    var explanation: String {
        switch self {
        case .open:
            return "Veřejné API bez souhlasu a bez zvláštních oprávnění. Stejně ho může číst každá aplikace z App Storu."
        case .consent:
            return "Veřejné API, ale iOS ho pustí až po vašem souhlasu. Řádek zůstane oranžový i po udělení souhlasu, aby bylo pořád vidět, na čem hodnota stojí."
        case .entitlement(let name):
            return "API existuje, ale iOS ho pustí jen aplikaci, která má v podpisu entitlement „\(name)“. Ten přiděluje Apple na žádost. Lactus žádný entitlement nemá."
        case .declined:
            return "Veřejné API existuje a dalo by se použít. Lactus ho záměrně nepoužívá; proč, říká důvod u položky."
        case .closed:
            return "Žádné veřejné API to aplikacím nedává. Data má jen systém a nanejvýš je ukáže v Nastavení."
        case .hardware:
            return "Na tomto zařízení chybí senzor nebo služba, typicky v simulátoru nebo na starším modelu."
        }
    }
}

/// Druh přístupu bez podrobností. Slouží pro legendu a pro řazení šedé zóny.
enum AccessKind: CaseIterable, Identifiable {
    case open, consent, entitlement, declined, closed, hardware

    var id: Self { self }

    var title: String {
        switch self {
        case .open: return "Volně dostupné"
        case .consent: return "Se souhlasem"
        case .entitlement: return "Jen se zvláštním oprávněním"
        case .declined: return "Lactus záměrně nepoužívá"
        case .closed: return "iOS neposkytuje"
        case .hardware: return "Toto zařízení nemá"
        }
    }

    /// Jedna věta do legendy. Doplňuje název, neopakuje ho.
    var legend: String {
        switch self {
        case .open: return "Čte každá aplikace bez ptaní."
        case .consent: return "Poloha při používání, nebo Pohyb a fitness. Lactus o ně žádá až tlačítkem."
        case .entitlement: return "Oprávnění přiděluje Apple na žádost. Lactus žádné nemá."
        case .declined: return "API existuje, ale Lactus by kvůli němu musel nahrávat, číst Zdraví nebo zbytečně opotřebovat úložiště."
        case .closed: return "Data má jen systém, nanejvýš je ukáže v Nastavení."
        case .hardware: return "Chybí senzor, typicky v simulátoru nebo na starším modelu."
        }
    }

    var symbol: String {
        switch self {
        case .open: return "checkmark.circle.fill"
        case .consent: return "hand.raised.fill"
        case .entitlement: return "key.fill"
        case .declined: return "nosign"
        case .closed: return "lock.fill"
        case .hardware: return "iphone.slash"
        }
    }
}

/// Souhlasy, o které Lactus může požádat. Mikrofon, fotky ani Zdraví mezi nimi nejsou.
enum Consent: String, CaseIterable, Identifiable {
    case location
    case motion

    var id: String { rawValue }

    var title: String {
        switch self {
        case .location: return "Poloha při používání"
        case .motion: return "Pohyb a fitness"
        }
    }

    /// Co přesně souhlas v Lactusu odemyká a co ne.
    var unlocks: String {
        switch self {
        case .location:
            return "Souřadnice a jejich přesnost, nadmořskou výšku, rychlost, kurz, patro a kompas včetně skutečného severu. Jen když je Lactus otevřený, na pozadí polohu nečte. Když povolíte jen přibližnou polohu, iOS souřadnice záměrně rozmaže."
        case .motion:
            return "Kroky, vzdálenost, patra, tempo, kadenci, druh aktivity, absolutní výšku a od iOS 17.4 i barometr (tlak a relativní výšku). Akcelerometr, gyroskop, magnetometr a náklon souhlas nepotřebují."
        }
    }

    var settingsPath: String {
        switch self {
        case .location: return "Nastavení › Soukromí a zabezpečení › Polohové služby › Lactus"
        case .motion: return "Nastavení › Soukromí a zabezpečení › Pohyb a fitness"
        }
    }

    /// Aktuální stav souhlasu slovy. Jen čte, o nic nežádá.
    @MainActor
    var statusText: String {
        switch self {
        case .location:
            let manager = CLLocationManager()
            switch manager.authorizationStatus {
            case .notDetermined: return "Zatím nežádáno"
            case .denied: return "Odepřeno"
            case .restricted: return "Omezeno správou zařízení"
            case .authorizedWhenInUse, .authorizedAlways:
                return manager.accuracyAuthorization == .fullAccuracy ? "Uděleno, přesná poloha" : "Uděleno, jen přibližná poloha"
            @unknown default: return "Neznámý stav"
            }
        case .motion:
            switch CMMotionActivityManager.authorizationStatus() {
            case .notDetermined: return "Zatím nežádáno"
            case .denied: return "Odepřeno"
            case .restricted: return "Omezeno správou zařízení"
            case .authorized: return "Uděleno"
            @unknown default: return "Neznámý stav"
            }
        }
    }
}
