import SwiftUI

/// A round button of Liquid Glass holding one symbol. Its name is in the tooltip, not under it.
/// While on, the glass takes the button's colour.
struct GlassIconButton: View {
    let symbol: String
    let help: String
    var tint: Color?
    var size: CGFloat = 32
    /// A short name beside the symbol; without it the button is a disc.
    var label: String?
    /// Beats while something is under way (a recording).
    var pulsing = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    /// Counts the times the pointer arrived, for the symbol's small bounce.
    @State private var arrivals = 0

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.4, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.pulse, options: .repeating, isActive: pulsing && !reduceMotion)
                    .symbolEffect(.bounce, value: reduceMotion ? 0 : arrivals)
                if let label {
                    // Held to the room there is: a wider name would spill out of its capsule.
                    Text(label).font(.ui(.control, .medium)).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .foregroundStyle(tint == nil ? Color.primary : Color.white)
            .padding(.horizontal, label == nil ? 0 : size * 0.31)
            .frame(minWidth: size, minHeight: size, maxHeight: size)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassCapsule(tint: tint)
        // Lit from within while the pointer is on it, as the system's glass controls are.
        .overlay(Capsule().fill(Color.white.opacity(hovering && isEnabled ? 0.08 : 0)).allowsHitTesting(false))
        .scaleEffect(hovering && isEnabled && !reduceMotion ? (label == nil ? 1.05 : 1.02) : 1)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { inside in
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.28, bounce: 0.25)) { hovering = inside }
            if inside, isEnabled { arrivals += 1 }
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Glass shapes near each other melt together, as the system's do. Plain before macOS 26.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

extension View {
    /// A capsule of Liquid Glass behind the view; a faint capsule before macOS 26.
    @ViewBuilder func glassCapsule() -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: Capsule())
        } else {
            background(Color(nsColor: .controlBackgroundColor).opacity(0.9), in: Capsule())
        }
    }

    /// A capsule of interactive Liquid Glass, tinted when given a colour: a disc while the
    /// view is as wide as it is tall. A faint capsule before macOS 26.
    @ViewBuilder func glassCapsule(tint: Color?) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(tint.map { Glass.regular.tint($0).interactive() } ?? Glass.regular.interactive(), in: Capsule())
        } else {
            background(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(Color.primary.opacity(0.07)), in: Capsule())
        }
    }
}
