import SwiftUI

// ===== Sdílený kód launcheru (v Dispečinku stejný, tam Color.dAccent z jeho Theme) =====

enum AppModule: String, CaseIterable, Identifiable {
    case dispecink, neon, lactus

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dispecink: return "Dispečink"
        case .neon: return "Neon"
        case .lactus: return "Lactus"
        }
    }

    var symbol: String {
        switch self {
        case .dispecink: return "tray.full.fill"
        case .neon: return "binoculars.fill"
        case .lactus: return "waveform.path.ecg"
        }
    }

    var tint: Color {
        switch self {
        case .dispecink: return .dAccent
        case .neon: return .teal
        case .lactus: return .green
        }
    }

    /// Klíč v UserDefaults: otevřený modul, prázdný řetězec = launcher.
    static let storageKey = "modul"
}

/// Domovská obrazovka s ikonami modulů. Modul se otevře zvětšením z ikony.
struct LauncherView: View {
    let namespace: Namespace.ID
    let open: (AppModule) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 20), count: 3)

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 32) {
                ForEach(AppModule.allCases) { module in
                    Button { open(module) } label: {
                        LauncherIcon(module: module, namespace: namespace)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 72)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

struct LauncherIcon: View {
    let module: AppModule
    let namespace: Namespace.ID

    var body: some View {
        VStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(module.tint.gradient)
                .frame(width: 76, height: 76)
                .overlay {
                    Image(systemName: module.symbol)
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .matchedTransitionSource(id: module, in: namespace)
            Text(module.title)
                .font(.footnote)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Návrat na launcher, vlevo nahoře v každém modulu.
struct ModulesButton: View {
    @AppStorage(AppModule.storageKey) private var modul = AppModule.dispecink.rawValue

    var body: some View {
        Button { modul = "" } label: {
            Image(systemName: "square.grid.2x2")
        }
        .accessibilityLabel("Moduly")
    }
}

// ===== Jen pro náhled v CI =====

extension Color {
    static let dAccent = Color.indigo
}

struct NahledRoot: View {
    @AppStorage(AppModule.storageKey) private var modulRaw = ""
    @Namespace private var launcher

    private var opened: Binding<AppModule?> {
        Binding(get: { AppModule(rawValue: modulRaw) }, set: { modulRaw = $0?.rawValue ?? "" })
    }

    var body: some View {
        LauncherView(namespace: launcher) { modulRaw = $0.rawValue }
            .fullScreenCover(item: opened) { module in
                content(module)
                    .navigationTransition(.zoom(sourceID: module, in: launcher))
            }
    }

    @ViewBuilder
    private func content(_ module: AppModule) -> some View {
        switch module {
        case .lactus:
            LactusView { ModulesButton() }
        default:
            NavigationStack {
                ContentUnavailableView(module.title, systemImage: module.symbol,
                                       description: Text("V náhledu jen zástupce, v Dispečinku tu je skutečný modul."))
                    .navigationTitle(module.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { ModulesButton() } }
            }
        }
    }
}
