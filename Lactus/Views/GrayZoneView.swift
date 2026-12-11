import SwiftUI

/// Všechno, co Lactus neukazuje, rozdělené podle důvodu. Jen šedé položky iOS opravdu nedává.
struct GrayZoneView: View {
    @Environment(Monitor.self) private var monitor
    @State private var selection: MetricRef?

    private struct Item: Identifiable {
        let id: String
        let providerID: String
        let symbol: String
        let metric: Metric
    }

    /// Pořadí sekcí: nejdřív to, co by šlo, potom to, co nejde vůbec.
    private let order: [AccessKind] = [.entitlement, .declined, .closed, .hardware]

    private func items(_ kind: AccessKind) -> [Item] {
        monitor.providers.flatMap { provider in
            provider.grayMetrics
                .filter { $0.access.kind == kind }
                .map { Item(id: provider.id + "/" + $0.id, providerID: provider.id, symbol: provider.systemImage, metric: $0) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Tady je všechno, co Lactus neukazuje, i s důvodem. Opravdu zavřené jsou jen šedé položky. U fialových a modrých API existuje, jen chce oprávnění od Applu, nebo ho Lactus záměrně nepoužívá.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(order) { kind in
                    let list = items(kind)
                    if !list.isEmpty {
                        Section {
                            ForEach(list) { item in
                                GrayMetricRow(metric: item.metric, symbol: item.symbol) {
                                    selection = MetricRef(provider: item.providerID, metric: item.metric.id)
                                }
                            }
                        } header: {
                            Label {
                                Text("\(kind.title) (\(list.count))")
                            } icon: {
                                Image(systemName: kind.symbol)
                                    .foregroundStyle(kind.color)
                            }
                        } footer: {
                            Text(kind.legend)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Mimo dosah")
            .toolbar { LactusCloseToolbar() }
            .sheet(item: $selection) { ref in
                MetricInfoSheet(ref: ref)
                    .environment(monitor)
            }
        }
    }
}
