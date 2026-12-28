import AppKit
import SwiftUI

/// The sizes text comes in, and nothing between them. The menu bar panel, the window and its
/// narrow layout all pick from these.
enum TypeSize: CGFloat {
    /// Only for glyphs beside words (chevrons, arrows, ✕) and the "Local" badge.
    case mini = 10
    /// Small print: a setting's description, times, headings over a list.
    case small = 11
    /// What is written on a control, and text beside the main one.
    case control = 12
    case body = 13
    case title = 15
    case heading = 22
    case display = 26
}

extension Font {
    static func ui(_ size: TypeSize, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size.rawValue, weight: weight, design: design)
    }
}

/// How round corners are. What isn't one of these is a capsule or a circle.
enum Radius {
    /// Keys, glyph boxes, the square under a hovered button.
    static let small: CGFloat = 5
    /// The pane set into the window, 7 points from an edge that turns with about 14: near
    /// enough the same centre. Also the chosen row of the sidebar and wells inside a card.
    static let pane: CGFloat = 8
    static let card: CGFloat = 10
    /// What floats over the panel.
    static let floating: CGFloat = 12
}

enum Metrics {
    /// The height of buttons, menus and switches of a few choices.
    static let control: CGFloat = 22
    /// From the edge of a list to its words.
    static func rowInset(_ wide: Bool) -> CGFloat { wide ? 14 : 10 }
    /// A list's row of one line, as tall in Dictionary and Snippets as at Home.
    static func row(_ wide: Bool) -> CGFloat { wide ? 36 : 26 }
    /// The strip of buttons over a list.
    static func listHeader(_ wide: Bool) -> CGFloat { wide ? 42 : 34 }
}

extension Color {
    /// Secondary text. The system's own grey is made for its opaque windows: on this window's
    /// glass it falls to 3 to 1, and small text needs 4.5. Solid with Increase Contrast.
    static let quiet = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.isDark
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { return dark ? .white : .black }
        return NSColor(white: dark ? 1 : 0, alpha: dark ? 0.74 : 0.67)
    })

    /// What isn't written yet: the words in an empty field.
    static let faint = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(white: appearance.isDark ? 1 : 0, alpha: appearance.isDark ? 0.52 : 0.5)
    })

    /// The chosen one of a few, lifted off its track: lighter than it in light and in dark.
    static let raised = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(white: 1, alpha: appearance.isDark ? 0.24 : 0.95)
    })
}

private extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]).map { $0 == .darkAqua || $0 == .vibrantDark } ?? false
    }
}

/// The one button for doing something: a grey capsule, or in the accent colour when it is the
/// step the user is waiting on. The accent isn't used for any other words.
struct ActionButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.ui(.control, .medium))
            .lineLimit(1)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .frame(height: Metrics.control)
            .background(prominent ? Color.accentColor.opacity(configuration.isPressed ? 0.75 : 1)
                            : Color.primary.opacity(configuration.isPressed ? 0.16 : 0.08), in: Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.4)
    }
}

extension ButtonStyle where Self == ActionButtonStyle {
    static var action: ActionButtonStyle { ActionButtonStyle() }
    static var mainAction: ActionButtonStyle { ActionButtonStyle(prominent: true) }
}
