import Charts
import SwiftUI

extension AccessKind {
    /// Každá barva má jednu roli: říká, co hodnota potřebuje.
    var color: Color {
        switch self {
        case .open: return .green
        case .consent: return .orange
        case .entitlement: return .purple
        case .declined: return .blue
        case .closed, .hardware: return .gray
        }
    }
}

/// Barevná značka přístupu na začátku řádku.
struct AccessGlyph: View {
    let kind: AccessKind

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.footnote)
            .foregroundStyle(kind.color)
            .frame(width: 20)
            .accessibilityLabel(kind.title)
    }
}

/// Odkaz na jednu metriku jednoho poskytovatele. List „i“ si podle něj čte živou hodnotu.
struct MetricRef: Identifiable, Hashable {
    let provider: String
    let metric: String
    var id: String { provider + "/" + metric }
}

struct MetricRow: View {
    let metric: Metric
    let onInfo: () -> Void

    var body: some View {
        Button(action: onInfo) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                AccessGlyph(kind: metric.access.kind)
                VStack(alignment: .leading, spacing: 2) {
                    Text(metric.name)
                        .foregroundStyle(.primary)
                    if let source = metric.source {
                        // Název API se nemá lámat uprostřed slova; radši se zmenší, celý je v listu „i“.
                        Text(source)
                            .font(.caption2)
                            .monospaced()
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    if case .derived(_, let note) = metric.status {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                valueView
                    .multilineTextAlignment(.trailing)
                Image(systemName: "info.circle")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ukáže původ hodnoty a co k ní je potřeba")
    }

    @ViewBuilder
    private var valueView: some View {
        switch metric.status {
        case .available(let value):
            Text(value)
                .monospacedDigit()
        case .derived(let value, _):
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "function")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        case .permissionNeeded(let reason):
            VStack(alignment: .trailing, spacing: 2) {
                Text("Vyžaduje souhlas")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        case .unavailable, .unsupported:
            EmptyView()
        }
    }
}

/// Řádek mimo dosah: název a důvod. Vlevo buď značka přístupu, nebo ikona sekce, ze které je.
struct GrayMetricRow: View {
    let metric: Metric
    var symbol: String? = nil
    let onInfo: () -> Void

    var body: some View {
        Button(action: onInfo) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                } else {
                    AccessGlyph(kind: metric.access.kind)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(metric.name)
                    if let reason = metric.reason {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "info.circle")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

struct ActionRow: View {
    let action: MetricAction

    var body: some View {
        switch action.kind {
        case .button(let handler):
            Button {
                handler()
            } label: {
                Label(action.title, systemImage: action.systemImage)
            }
        case .toggle(let isOn, let set):
            Toggle(isOn: Binding(get: { isOn() }, set: { set($0) })) {
                Label(action.title, systemImage: action.systemImage)
            }
        }
    }
}

/// Malý graf posledních vzorků. Jen to, co aplikace sama naměřila za běhu.
struct SparklineRow: View {
    let series: MetricSeries

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(series.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let last = series.samples.last {
                    Text(series.unit == "B/s" ? Fmt.rate(last.value) : Fmt.num(last.value, 1) + " " + series.unit)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            Chart(series.samples) { sample in
                AreaMark(x: .value("Čas", sample.date), y: .value(series.name, sample.value))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(LinearGradient(colors: [Color.accentColor.opacity(0.35), .clear],
                                                    startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Čas", sample.date), y: .value(series.name, sample.value))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Color.accentColor)
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartYScale(domain: yDomain)
            .frame(height: 44)
            .accessibilityLabel("\(series.name), posledních \(series.samples.count) vzorků")
        }
        .padding(.vertical, 2)
    }

    private var yDomain: ClosedRange<Double> {
        if let range = series.range { return range }
        let values = series.samples.map(\.value)
        guard let lo = values.min(), let hi = values.max() else { return 0...1 }
        let pad = max((hi - lo) * 0.15, 0.01)
        return (lo - pad)...(hi + pad)
    }
}
