import AppKit
import DictationCore
import SwiftUI

/// "What's new", as the system's own apps tell it: one sheet, a symbol, a few words and a
/// sentence per feature, and Continue. A feature that can be tried has a small arrow that opens it.
struct NewsView: View {
    let pages: [NewsPage]
    var perform: (NewsAction) -> Void = { _ in }
    var close: () -> Void = {}

    static let size = NSSize(width: 420, height: 580)

    var body: some View {
        VStack(spacing: 0) {
            Text(tr("Novedades", "What's New"))
                .font(.ui(.display, .bold))
                .padding(.top, 40)
            if let title = releaseTitle {
                Text(title).font(.ui(.body)).foregroundStyle(Color.quiet).padding(.top, 4)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { _, page in row(page.step) }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 26)
            }
            .scrollIndicators(.never)
            Button { close() } label: {
                Text(tr("Continuar", "Continue")).frame(width: 200)
            }
            .prominentGlassButton()
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .padding(.bottom, 26)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .ignoresSafeArea()
    }

    /// The release's name, when all the features are from one.
    private var releaseTitle: String? {
        let titles = Set(pages.map(\.release.title))
        return titles.count == 1 ? titles.first : nil
    }

    private func row(_ step: NewsStep) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: step.symbol)
                .font(.ui(.heading, .regular))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(.ui(.body, .semibold))
                Text(step.body)
                    .font(.ui(.control))
                    .foregroundStyle(Color.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let action = step.action {
                GlassIconButton(symbol: "arrow.up.forward", help: tr("Pruébalo", "Try it"), size: 22) { perform(action) }
            }
        }
    }
}

extension View {
    /// The system's prominent button: Liquid Glass in the accent colour on macOS 26.
    @ViewBuilder func prominentGlassButton() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
    }
}

/// The news window: on glass like the main one, in the middle of the screen.
final class NewsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let perform: (NewsAction) -> Void

    init(perform: @escaping (NewsAction) -> Void) {
        self.perform = perform
    }

    func show(_ releases: [NewsRelease]) {
        let pages = News.pages(releases)
        guard !pages.isEmpty else { return }
        window?.close()
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: NewsView.size),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = tr("Novedades de Musita", "What's new in Musita")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        let view = NewsView(pages: pages, perform: perform) { [weak window] in window?.close() }
        window.contentView = MainWindow.onGlass(NSHostingView(rootView: view), size: NewsView.size)
        window.center()
        window.delegate = self
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}
