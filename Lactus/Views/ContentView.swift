import SwiftUI

struct ContentView: View {
    @Environment(Monitor.self) private var monitor
    /// `-LactusTab 1` otevře rovnou druhou záložku (jen pro snímky obrazovky v CI).
    @State private var tab = UserDefaults.standard.integer(forKey: "LactusTab")

    var body: some View {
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

#Preview {
    ContentView()
        .environment(Monitor())
}
