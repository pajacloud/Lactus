import SwiftUI

/// Celý Lactus jako jeden pohled. Používá ho vlastní aplikace i Dispečink, kde je Lactus modulem.
/// Měření běží, jen když je pohled vidět a aplikace v popředí.
public struct LactusView: View {
    @State private var monitor = Monitor()
    @Environment(\.scenePhase) private var scenePhase
    private let onClose: (() -> Void)?
    private let leading: AnyView?

    /// `onClose`: když je Lactus vnořený v jiné aplikaci, ukáže se vlevo nahoře křížek.
    public init(onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        self.leading = nil
    }

    /// Vlastní prvek vlevo nahoře na každé obrazovce Lactusu, třeba přepínač modulů hostitelské aplikace.
    public init<Leading: View>(@ViewBuilder leading: () -> Leading) {
        self.onClose = nil
        self.leading = AnyView(leading())
    }

    public var body: some View {
        ContentView()
            .environment(monitor)
            .environment(\.lactusClose, onClose.map(LactusClose.init))
            .environment(\.lactusLeading, leading)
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

private struct LactusLeadingKey: EnvironmentKey {
    static let defaultValue: AnyView? = nil
}

extension EnvironmentValues {
    var lactusClose: LactusClose? {
        get { self[LactusCloseKey.self] }
        set { self[LactusCloseKey.self] = newValue }
    }

    var lactusLeading: AnyView? {
        get { self[LactusLeadingKey.self] }
        set { self[LactusLeadingKey.self] = newValue }
    }
}

/// Prvek hostitelské aplikace, nebo křížek, vlevo v navigační liště. Ve samostatné aplikaci se neukáže nic.
struct LactusCloseToolbar: ToolbarContent {
    @Environment(\.lactusClose) private var close
    @Environment(\.lactusLeading) private var leading

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if let leading {
                leading
            } else if let close {
                Button(action: close.action) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Zavřít Lactus")
            }
        }
    }
}
