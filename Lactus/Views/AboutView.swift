import SwiftUI

struct AboutView: View {
    @Environment(\.scenePhase) private var scenePhase
    /// Po návratu z Nastavení se stav souhlasů přečte znovu.
    @State private var refresh = 0

    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Princip") {
                    principle("Jen veřejná API.", "Žádný IOKit ani privátní frameworky, nic, co by neprošlo App Storem.")
                    principle("Nic si nevymýšlíme.", "Každá hodnota má uvedený zdroj. Co Lactus neukazuje, je v záložce Mimo dosah i s důvodem.")
                    principle("Barva říká přístup.", "Zelená volně, oranžová se souhlasem, fialová jen s oprávněním od Applu, modrá záměrně nepoužité, šedá zavřené.")
                    principle("Odvozené je označené.", "Rychlost vybíjení nebo zatížení CPU počítá Lactus sám a u čísla píše z čeho.")
                    principle("Souhlas až na vyžádání.", "Poloha a Pohyb a fitness se žádají tlačítkem, ne při startu. Od iOS 17.4 pod Pohyb a fitness patří i barometr.")
                    principle("Nic neopouští telefon.", "Žádná síť, analytika ani ukládání. Historie grafů žije jen v paměti za běhu.")
                }
                Section {
                    ForEach(Consent.allCases) { consent in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(consent.title)
                                Spacer()
                                Text(consent.statusText)
                                    .foregroundStyle(.secondary)
                            }
                            Text(consent.unlocks)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("Mikrofon, kamera, fotky, Zdraví", value: "nežádá")
                    LabeledContent("Entitlementy od Applu", value: "žádné")
                } header: {
                    Text("Přístupy")
                } footer: {
                    Text("Souhlasy změníte v Nastavení › Soukromí a zabezpečení.")
                }
                .id(refresh)
                Section("Proč to tak je") {
                    Text("Na Macu může nástroj jako AlDente číst SMC a IOKit. Na iOS je to zakázané: zdraví baterie, teploty, síla signálu a surová GNSS data má jen systém. Aplikace, které tyto hodnoty „ukazují“, je buď odhadují, nebo je opisují z toho, co uživatel vidí v Nastavení. Lactus raději ukáže prázdné místo s důvodem než vymyšlené číslo.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Section("Aplikace") {
                    LabeledContent("Verze", value: version)
                    LabeledContent("Minimální iOS", value: "17.0")
                    LabeledContent("Síťová komunikace", value: "žádná")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("O aplikaci")
            .toolbar { LactusCloseToolbar() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refresh += 1 }
            }
        }
    }

    private func principle(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).fontWeight(.semibold)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }
}
