import SwiftUI

/// Celý Lactus jako jeden pohled. Používá ho vlastní aplikace i Dispečink, kde je Lactus modulem.
/// Měření běží, jen když je pohled vidět a aplikace v popředí.
public struct LactusView: View {
    @State private var monitor = Monitor()
    @Environment(\.scenePhase) private var scenePhase
    private let onClose: (() -> Void)?

    /// `onClose`: když je Lactus vnořený v jiné aplikaci, ukáže se vlevo nahoře křížek.
    public init(onClose: (() -> Void)? = nil) {
        self.onClose = onClose
    }

    public var body: some View {
        ContentView()
            .environment(monitor)
            .environment(\.lactusClose, onClose.map(LactusClose.init))
            .onAppear { monitor.start() }
            .onDisappear { monitor.stop() }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active: monitor.start()
                case .background: monitor.stop()
                default: break
                }
            }
    }
}

struct LactusClose {
    let action: () -> Void
}

private struct LactusCloseKey: EnvironmentKey {
    static let defaultValue: LactusClose? = nil
}

extension EnvironmentValues {
    var lactusClose: LactusClose? {
        get { self[LactusCloseKey.self] }
        set { self[LactusCloseKey.self] = newValue }
    }
}

/// Křížek do navigační lišty. Ve samostatné aplikaci se neukáže.
struct LactusCloseToolbar: ToolbarContent {
    @Environment(\.lactusClose) private var close

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if let close {
                Button(action: close.action) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Zavřít Lactus")
            }
        }
    }
}
