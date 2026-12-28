import SwiftUI
import DictationCore

/// Where the window was, kept across the restart an update makes: "home", "settings.voice"…
struct WindowPlace: Equatable {
    var pane: Pane
    var tab: SettingsView.Tab

    init(pane: Pane, tab: SettingsView.Tab) {
        self.pane = pane
        self.tab = tab
    }

    init(saved: String) {
        let parts = saved.split(separator: ".").map(String.init)
        pane = parts.first.flatMap(Pane.init(rawValue:)) ?? .home
        tab = parts.dropFirst().first.flatMap(SettingsView.Tab.init(rawValue:)) ?? .general
    }

    var saved: String { pane == .settings ? "\(pane.rawValue).\(tab.rawValue)" : pane.rawValue }
}

enum Pane: String, CaseIterable, Identifiable {
    case home, dictionary, snippets, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Musita"
        case .dictionary: return tr("Diccionario", "Dictionary")
        case .snippets: return tr("Fragmentos", "Snippets")
        case .settings: return tr("Ajustes", "Settings")
        }
    }

    var help: String { self == .home ? tr("Historial", "History") : title }

    /// As listed in the sidebar.
    var name: String { self == .home ? tr("Inicio", "Home") : title }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .dictionary: return "character.book.closed"
        case .snippets: return "scissors"
        case .settings: return "gearshape"
        }
    }
}

/// Whether the window is wide enough for the full layout: a sidebar with names, and panes
/// with a heading and room around them. Narrower than that it is a strip of icons and plain rows.
private struct WideKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var wide: Bool {
        get { self[WideKey.self] }
        set { self[WideKey.self] = newValue }
    }
}

/// The main window, on one sheet of glass. Wide, it is a sidebar lying on the glass and the
/// chosen pane on a panel set into it; narrow, a title strip, a rail of icons and plain rows.
struct RootView: View {
    @ObservedObject var model: AppModel
    @State private var pane: Pane

    /// The title bar's height. Only text goes there: controls under a title bar don't
    /// reliably get clicks.
    static let strip: CGFloat = 28
    /// The width from which the full layout fits.
    static let wideFrom: CGFloat = 620

    /// The Settings tab to open on; only screenshots ask for one.
    private let settingsTab: SettingsView.Tab

    init(model: AppModel, pane: Pane = .home, settingsTab: SettingsView.Tab = .general) {
        self.model = model
        self.settingsTab = settingsTab
        _pane = State(initialValue: pane)
    }

    /// Watched so that choosing another language redraws every pane in it.
    @AppStorage(UILanguage.key) private var uiLanguage = UILanguage.system.rawValue

    var body: some View {
        Group {
            if model.showsWelcome {
                WelcomeView(model: model)
            } else if model.showsPasteGuide {
                WelcomeView(model: model, step: .paste, alone: true)
            } else {
                GeometryReader { geometry in
                    if geometry.size.width >= Self.wideFrom {
                        wide.environment(\.wide, true)
                    } else {
                        narrow
                    }
                }
            }
        }
        .id(uiLanguage)
        .ignoresSafeArea()
        .onReceive(model.$settingsRequest.compactMap { $0 }) { _ in pane = .settings }
        .onReceive(model.$homeRequest.compactMap { $0 }) { _ in pane = .home }
        .onAppear { model.shownPane = pane }
        .onChange(of: pane) { model.shownPane = pane }
    }

    @ViewBuilder private var chosen: some View {
        switch pane {
        case .home: HomeView(model: model)
        case .dictionary: DictionaryView(model: model)
        case .snippets: SnippetsView(model: model)
        case .settings: SettingsView(model: model, tab: settingsTab)
        }
    }

    private var wide: some View {
        HStack(spacing: 0) {
            Sidebar(model: model, pane: $pane).frame(width: 176)
            chosen
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // Nearly opaque: the glass is for the frame, not for reading through.
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                .clipShape(RoundedRectangle(cornerRadius: Radius.pane, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.pane, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
                .padding([.top, .trailing, .bottom], 7)
        }
        .font(.ui(.body))
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
    }

    private var narrow: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(pane.title).font(.ui(.control, .semibold))
                Spacer(minLength: 8)
                if pane == .home {
                    Text(HomeView.summary(model.stats))
                        .font(.ui(.small))
                        .monospacedDigit()
                        .foregroundStyle(Color.quiet)
                        .lineLimit(1)
                }
            }
            .padding(.leading, 78)  // past the window's buttons
            .padding(.trailing, 10)
            .frame(height: Self.strip)
            .allowsHitTesting(false)
            Hairline(inset: 0)
            HStack(spacing: 0) {
                Rail(model: model, pane: $pane)
                Divider().opacity(0.5)
                chosen.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .font(.ui(.control))
        // One even tint over the glass, enough to read by.
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.72))
    }
}

/// The wide layout's sidebar: the app's mark, the panes by name, and at the foot the engine
/// and Settings.
private struct Sidebar: View {
    @ObservedObject var model: AppModel
    @Binding var pane: Pane

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Image(nsImage: StatusIcon.image(.ready)).renderingMode(.template)
                Text("Musita").font(.ui(.title, .semibold))
                Text(tr("Local", "Local"))
                    .font(.ui(.mini, .medium))
                    .foregroundStyle(Color.quiet)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.75))
                    .help(tr("Todo funciona en este Mac", "Everything runs on this Mac"))
            }
            .padding(.horizontal, 9)
            .padding(.bottom, 14)
            ForEach([Pane.home, .dictionary, .snippets]) { item($0) }
            Spacer(minLength: 10)
            HStack(spacing: 6) {
                Circle().fill(model.engineColor).frame(width: 6, height: 6)
                Text(model.engineLine).font(.ui(.small)).foregroundStyle(Color.quiet).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            .help(model.engineHelp)
            item(.settings)
        }
        .padding(.top, 46)  // below the window's buttons
        .padding(.horizontal, 8)
        .padding(.bottom, 10)
    }

    private func item(_ item: Pane) -> some View {
        Button { pane = item } label: {
            HStack(spacing: 9) {
                Image(systemName: item.symbol).font(.ui(.body)).frame(width: 18)
                Text(item.name)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(Color.primary.opacity(pane == item ? 0.09 : 0), in: RoundedRectangle(cornerRadius: Radius.pane, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fontWeight(pane == item ? .medium : .regular)
        .foregroundStyle(pane == item ? Color.primary : Color.quiet)
    }
}

extension AppModel {
    var engineColor: Color {
        switch status {
        case .ready: return isRecording ? .red : .green
        case .loading, .downloading, .noModel: return .orange
        case .failed: return .red
        }
    }

    var engineLine: String {
        switch status {
        case let .ready(engine): return isRecording ? tr("Escuchando…", "Listening…") : engine
        case .loading: return tr("Cargando el modelo…", "Loading the model…")
        case .downloading: return engineDownload.map { tr("Descargando · \(Int($0.fraction * 100)) %", "Downloading · \(Int($0.fraction * 100))%") } ?? tr("Descargando el modelo…", "Downloading the model…")
        case .noModel: return tr("Falta el modelo", "No model yet")
        case .failed: return tr("El motor no se cargó", "Engine didn't load")
        }
    }

    var engineHelp: String {
        switch status {
        case let .ready(engine): return isRecording ? tr("Escuchando…", "Listening…") : tr("\(engine), funcionando en este Mac", "\(engine), running on this Mac")
        case .loading: return tr("Cargando el modelo…", "Loading the model…")
        case .downloading: return engineDownload.map { tr("Descargando el modelo: \($0.line)", "Downloading the model: \($0.line)") } ?? tr("Descargando el modelo…", "Downloading the model…")
        case .noModel: return tr("Falta el modelo: descárgalo en Inicio", "No model yet: download it in Home")
        case let .failed(why): return why
        }
    }
}

/// A pane's body. Narrow, it is the rows themselves, scrolling. Wide, it gets a heading, a
/// line about what the pane is for, and its rows on a card.
struct PaneFrame<Content: View>: View {
    let title: String
    let about: String
    @ViewBuilder var content: Content
    @Environment(\.wide) private var wide

    var body: some View {
        ScrollView {
            if wide {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.ui(.heading, .semibold))
                        Text(about).font(.ui(.control)).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 0) { content }.card()
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) { content }
            }
        }
    }
}

extension View {
    /// A faint rounded panel with a hairline edge, for a list or a group of figures.
    func card(radius: CGFloat = Radius.card) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
    }
}

/// The panes as icons, Settings at the foot, and a dot for the engine.
private struct Rail: View {
    @ObservedObject var model: AppModel
    @Binding var pane: Pane

    var body: some View {
        VStack(spacing: 2) {
            ForEach([Pane.home, .dictionary, .snippets]) { item($0) }
            Spacer(minLength: 4)
            Circle().fill(model.engineColor).frame(width: 5, height: 5).padding(.bottom, 5).help(model.engineHelp)
            item(.settings)
        }
        .padding(.vertical, 5)
        .frame(width: 34)
    }

    private func item(_ item: Pane) -> some View {
        Button { pane = item } label: {
            Image(systemName: item.symbol)
                .font(.ui(.control))
                .frame(width: 26, height: 22)
                .background(Color.primary.opacity(pane == item ? 0.1 : 0), in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(pane == item ? Color.primary : Color.quiet)
        .help(item.help)
    }

}

/// The thin line between rows.
struct Hairline: View {
    /// Where it starts; nil, under the words of the row.
    var inset: CGFloat?
    @Environment(\.wide) private var wide

    var body: some View {
        Divider().opacity(0.5).padding(.leading, inset ?? Metrics.rowInset(wide))
    }
}

/// A small-caps heading over a group of rows.
struct SectionLabel: View {
    let text: String
    @Environment(\.wide) private var wide

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.ui(.small, .semibold))
            .kerning(0.4)
            .foregroundStyle(Color.quiet)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.rowInset(wide))
            .padding(.top, wide ? 14 : 9)
            .padding(.bottom, 3)
    }
}

/// A line of secondary text where a list would be.
struct Notice: View {
    let text: String
    @Environment(\.wide) private var wide

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.ui(.small))
            .foregroundStyle(Color.quiet)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.rowInset(wide))
            .padding(.vertical, wide ? 14 : 10)
    }
}

/// A list row whose buttons only show under the pointer.
struct HoverRow<Content: View>: View {
    @ViewBuilder var content: (_ hovering: Bool) -> Content
    @State private var hovering = false

    var body: some View {
        content(hovering).onHover { hovering = $0 }
    }
}

/// A small icon button at the end of a row.
struct RowButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.ui(.small))
        .foregroundStyle(hovering && isEnabled ? Color.primary : Color.quiet)
        // A soft square around it while the pointer is on it; drawn outside its frame so rows
        // don't move.
        .background(RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
            .fill(Color.primary.opacity(hovering && isEnabled ? 0.09 : 0))
            .padding(-3))
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering = inside } }
        .help(help)
    }
}

/// A key as drawn on a keyboard.
struct KeyCap: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.ui(.small, .medium))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Color.primary.opacity(0.25)))
    }
}
