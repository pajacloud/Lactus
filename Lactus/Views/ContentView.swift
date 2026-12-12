import SwiftUI

struct ContentView: View {
    @Environment(Monitor.self) private var monitor
    @Environment(\.lactusModules) private var modules
    /// `-LactusTab 1` otevře rovnou druhou záložku (jen pro snímky obrazovky v CI).
    @State private var tab = UserDefaults.standard.integer(forKey: "LactusTab")

    /// Hodnota záložky, která místo přepnutí vrátí do launcheru hostitelské aplikace.
    private static let modulesTab = 99

    var body: some View {
        if #available(iOS 18.0, *), let modules {
            TabView(selection: $tab) {
                Tab("Senzory", systemImage: "waveform.path.ecg", value: 0) { SensorsView() }
                Tab("Mimo dosah", systemImage: "eye.slash", value: 1) { GrayZoneView() }
                    .badge(monitor.grayCount)
                Tab("O aplikaci", systemImage: "info.circle", value: 2) { AboutView() }
                // Role Hledat: iOS 26 ji kreslí jako samostatné skleněné tlačítko vpravo dole.
                Tab("Moduly", systemImage: "square.grid.2x2", value: Self.modulesTab, role: .search) {
                    Color.clear
                }
            }
            .onChange(of: tab) { old, new in
                if new == Self.modulesTab {
                    tab = old
                    modules.action()
                }
            }
        } else {
            TabView(selection: $tab) {
                SensorsView()
                    .tabItem { Label("Senzory", systemImage: "waveform.path.ecg") }
                    .tag(0)
                GrayZoneView()
                    .tabItem { Label("Mimo dosah", systemImage: "eye.slash") }
                    .badge(monitor.grayCount)
                    .tag(1)
                AboutView()
                    .tabItem { Label("O aplikaci", systemImage: "info.circle") }
                    .tag(2)
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(Monitor())
}
