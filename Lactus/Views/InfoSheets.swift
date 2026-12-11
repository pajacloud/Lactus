import SwiftUI

/// List „i“ jedné hodnoty: odkud je, co k ní iOS chce a co o ní zamlčí.
/// Hodnotu čte živě z poskytovatele, takže se v otevřeném listu dál mění.
struct MetricInfoSheet: View {
    let ref: MetricRef
    @Environment(Monitor.self) private var monitor
    @Environment(\.dismiss) private var dismiss

    private var provider: (any SensorProvider)? {
        monitor.providers.first { $0.id == ref.provider }
    }

    private var metric: Metric? {
        provider?.metrics.first { $0.id == ref.metric }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let metric {
                    content(metric)
                } else {
                    ContentUnavailableView("Hodnota už není k dispozici", systemImage: "questionmark.circle",
                                           description: Text("Mezitím se změnil stav senzoru nebo souhlasu."))
                }
            }
            .navigationTitle(metric?.name ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Hotovo") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func content(_ metric: Metric) -> some View {
        List {
            if let value = metric.value {
                Section {
                    Text(value)
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        .textSelection(.enabled)
                }
            }

            Section("Odkud hodnota je") {
                LabeledContent("Původ", value: originText(metric))
                if let source = metric.source {
                    LabeledContent("API") {
                        Text(source)
                            .monospaced()
                            .multilineTextAlignment(.trailing)
                    }
                }
                if let provider {
                    LabeledContent("Sekce", value: provider.title)
                }
                if case .derived(_, let note) = metric.status {
                    Text(note)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Co k ní iOS chce") {
                Label {
                    Text(metric.access.title)
                } icon: {
                    AccessGlyph(kind: metric.access.kind)
                }
                Text(metric.access.explanation)
                    .foregroundStyle(.secondary)
                if case .consent(let consent) = metric.access {
                    ConsentDetail(consent: consent)
                }
            }

            if !metric.isDerived, metric.value == nil, let reason = metric.reason {
                Section("Proč tu není číslo") {
                    Text(reason)
                }
            }

            if let info = metric.info {
                Section("Co je dobré vědět") {
                    Text(info)
                }
            }
        }
    }

    private func originText(_ metric: Metric) -> String {
        switch metric.status {
        case .available: return "Přečteno přímo ze systému"
        case .derived: return "Spočítáno v Lactusu"
        case .permissionNeeded: return "Čeká na souhlas"
        case .unsupported: return "Zařízení nemá"
        case .unavailable: return "Nezobrazuje se"
        }
    }
}

/// Stav jednoho souhlasu a co přesně odemyká.
struct ConsentDetail: View {
    let consent: Consent

    var body: some View {
        LabeledContent("Stav souhlasu", value: consent.statusText)
        VStack(alignment: .leading, spacing: 4) {
            Text("Co souhlas odemyká")
                .font(.subheadline.weight(.semibold))
            Text(consent.unlocks)
                .foregroundStyle(.secondary)
        }
        LabeledContent("Kde ho změnit") {
            Text(consent.settingsPath)
                .multilineTextAlignment(.trailing)
        }
    }
}

/// Vysvětlení barev: co znamenají a kdy se mění.
struct AccessLegendSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(AccessKind.allCases) { kind in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            AccessGlyph(kind: kind)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.title)
                                Text(kind.legend)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "function")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Spočítáno v Lactusu")
                            Text("Číslo nedal systém, Lactus ho dopočítal. Pod názvem je napsané jak.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Barva říká, co hodnota potřebuje")
                }

                Section("Kdy se barva mění") {
                    Text("Barva se neřídí tím, jestli jste souhlas už dali. Oranžový řádek zůstane oranžový i po povolení, jen místo výzvy ukáže číslo.")
                    Text("Šedá je jen pro to, co Lactus ukázat nemůže. Když telefon senzor nemá, řádek zešedne a přesune se do záložky Mimo dosah.")
                    Text("Fialová a modrá jsou v Mimo dosah taky, ale z jiného důvodu než šedá: API existuje, jen ho Lactus nemůže (chybí oprávnění od Applu) nebo nechce použít.")
                }

                Section("Souhlasy, o které Lactus žádá") {
                    ForEach(Consent.allCases) { consent in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(consent.title)
                                Spacer()
                                Text(consent.statusText)
                                    .foregroundStyle(.secondary)
                            }
                            Text(consent.unlocks)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("O co Lactus nežádá nikdy") {
                    Text("Mikrofon, kamera, fotky, kontakty, Zdraví ani poloha na pozadí. Žádný entitlement od Applu. Nic se neukládá ani neodesílá.")
                }
            }
            .navigationTitle("Barvy a přístupy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Hotovo") { dismiss() }
                }
            }
        }
    }
}
