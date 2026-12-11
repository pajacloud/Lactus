import SwiftUI

struct SensorsView: View {
    @Environment(Monitor.self) private var monitor
    @State private var selection: MetricRef?
    @State private var showLegend = false

    var body: some View {
        NavigationStack {
            List {
                LegendRow { showLegend = true }
                ForEach(0..<monitor.providers.count, id: \.self) { index in
                    let provider = monitor.providers[index]
                    ProviderSection(provider: provider) { metric in
                        selection = MetricRef(provider: provider.id, metric: metric.id)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Lactus")
            .toolbar {
                LactusCloseToolbar()
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        monitor.toggle()
                    } label: {
                        Image(systemName: monitor.isRunning ? "pause.fill" : "play.fill")
                    }
                    .accessibilityLabel(monitor.isRunning ? "Pozastavit měření" : "Spustit měření")
                }
            }
            .sheet(item: $selection) { ref in
                MetricInfoSheet(ref: ref)
                    .environment(monitor)
            }
            .sheet(isPresented: $showLegend) {
                AccessLegendSheet()
            }
            .onAppear(perform: openFromLaunchArguments)
        }
    }

    /// Jen pro snímky obrazovky v CI: `-LactusLegend YES` nebo `-LactusInfo battery/level`.
    private func openFromLaunchArguments() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "LactusLegend") {
            showLegend = true
        } else if let path = defaults.string(forKey: "LactusInfo") {
            let parts = path.split(separator: "/").map(String.init)
            if parts.count == 2 {
                selection = MetricRef(provider: parts[0], metric: parts[1])
            }
        }
    }
}

/// Jeden řádek nahoře: všechny barvy vedle sebe a cesta k jejich vysvětlení.
private struct LegendRow: View {
    let onOpen: () -> Void

    var body: some View {
        Section {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    HStack(spacing: 2) {
                        ForEach(AccessKind.allCases.filter { $0 != .hardware }) { kind in
                            AccessGlyph(kind: kind)
                        }
                    }
                    Text("Co znamenají barvy")
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "info.circle")
                        .foregroundStyle(.tint)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } footer: {
            Text("Ťukněte na kterýkoli řádek: uvidíte, odkud hodnota je, co k ní iOS chce a co o ní zamlčí.")
        }
    }
}

struct ProviderSection: View {
    let provider: any SensorProvider
    let onInfo: (Metric) -> Void
    @State private var showGray = false

    var body: some View {
        Section {
            ForEach(provider.series) { series in
                if series.samples.count >= 2 {
                    SparklineRow(series: series)
                }
            }
            ForEach(provider.visibleMetrics) { metric in
                MetricRow(metric: metric) { onInfo(metric) }
            }
            ForEach(provider.actions) { action in
                ActionRow(action: action)
            }
            if !provider.grayMetrics.isEmpty {
                DisclosureGroup(isExpanded: $showGray) {
                    ForEach(provider.grayMetrics) { metric in
                        GrayMetricRow(metric: metric) { onInfo(metric) }
                    }
                } label: {
                    Label("Mimo dosah (\(provider.grayMetrics.count))", systemImage: "eye.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Label(provider.title, systemImage: provider.systemImage)
        }
    }
}
