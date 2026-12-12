import SwiftUI

struct ContentView: View {
    @Environment(Monitor.self) private var monitor
    @Environment(\.lactusModules) private var modules
    /// `-LactusTab 2` otevře rovnou třetí záložku (jen pro snímky obrazovky v CI).
    @State private var tab = UserDefaults.standard.integer(forKey: "LactusTab")

    var body: some View {
        TabView(selection: $tab) {
            OverviewView { tab = 1 }
                .tabItem { Label("Přehled", systemImage: "gauge.with.dots.needle.33percent") }
                .tag(0)
            SensorsView()
                .tabItem { Label("Expert", systemImage: "waveform.path.ecg") }
                .tag(1)
            GrayZoneView()
                .tabItem { Label("Mimo dosah", systemImage: "eye.slash") }
                .badge(monitor.grayCount)
                .tag(2)
            AboutView()
                .tabItem { Label("O aplikaci", systemImage: "info.circle") }
                .tag(3)
        }
        .overlay(alignment: .bottomTrailing) {
            if let modules {
                ModulesGlassButton(action: modules.action)
                    .padding(.trailing, 20)
                    .padding(.bottom, 66) // těsně nad lištou záložek
            }
        }
    }
}

/// Skleněné kolečko ▦ vpravo dole: návrat do launcheru hostitelské aplikace, na dosah palce.
struct ModulesGlassButton: View {
    let action: () -> Void

    var body: some View {
        let label = Image(systemName: "square.grid.2x2")
            .font(.title3.weight(.medium))
            .frame(width: 52, height: 52)
        Group {
            if #available(iOS 26.0, *) {
                Button(action: action) { label }
                    .buttonStyle(.glass)
            } else {
                Button(action: action) { label }
                    .buttonStyle(.bordered)
            }
        }
        .buttonBorderShape(.circle)
        .accessibilityLabel("Moduly")
    }
}

#Preview {
    ContentView()
        .environment(Monitor())
}
