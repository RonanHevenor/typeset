import SwiftUI

// The app's own look, apart from the paper it lays out: ink on paper. One mark, the delta from the app icon, and
// one emphasis, a solid tile of the text colour with the window's colour for its lettering (white on dark, black
// on light). Colour in the app's chrome is kept for meaning: red for problems, orange for what's pending or
// differs, green for done.

/// The delta from the app icon: an open triangle of one line weight.
struct DeltaMark: Shape {
    /// The line, as a part of the mark's height.
    var weight: CGFloat = 0.155

    func path(in r: CGRect) -> Path {
        let h = r.height, w = min(r.width, h * 2 / sqrt(3))
        let apex = CGPoint(x: r.midX, y: r.minY), left = CGPoint(x: r.midX - w / 2, y: r.maxY), right = CGPoint(x: r.midX + w / 2, y: r.maxY)
        let line = weight * h
        let slope = hypot(h, w / 2) / (w / 2)
        let top = apex.y + line * slope, foot = r.maxY - line
        let half = max(0, (foot - top) * (w / 2) / h)
        var p = Path()
        p.move(to: apex); p.addLine(to: left); p.addLine(to: right); p.closeSubpath()
        if half > 0 {
            p.move(to: CGPoint(x: r.midX, y: top)); p.addLine(to: CGPoint(x: r.midX + half, y: foot)); p.addLine(to: CGPoint(x: r.midX - half, y: foot)); p.closeSubpath()
        }
        return p
    }
}

/// "Typeset" and the delta, in the text colour.
struct Wordmark: View {
    var size: CGFloat = 28
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size * 0.22) {
            Text("Typeset")
                .font(Theme.wordmark(size))
                .tracking(-0.02 * size)
                .foregroundStyle(Theme.ink)
            DeltaMark()
                .fill(Theme.ink, style: FillStyle(eoFill: true))
                .frame(width: size * 0.84, height: size * 0.72)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Typeset")
    }
}

/// The window's main action: a solid tile of the text colour. It gives a little under the pointer and when pressed.
struct ProminentStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        Pressable(configuration: configuration, enabled: enabled)
    }

    private struct Pressable: View {
        let configuration: Configuration
        let enabled: Bool
        @State private var hovering = false
        var body: some View {
            configuration.label
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.onInk)
                .padding(.horizontal, 13)
                .padding(.vertical, 5)
                .background(Capsule().fill(Theme.ink.opacity(!enabled ? 0.3 : configuration.isPressed ? 0.7 : hovering ? 0.88 : 1)))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(.snappy(duration: 0.14), value: configuration.isPressed)
                .animation(.snappy(duration: 0.14), value: hovering)
        }
    }
}

/// The Setup · Edit · Compose switcher: three equal segments and one solid tile behind them, which slides
/// to the step chosen. The tile is one view moved by the step's place (not a tile per segment matched to the
/// next), so it glides whatever else the toolbar is doing.
struct StepSwitcher: View {
    let selection: Stage
    let go: (Stage) -> Void
    @State private var hovered: Stage?
    /// The step the tile is on: the chosen one, a moment later, when the window's slide starts (`StepSlide`).
    @State private var shown: Stage?

    var body: some View {
        let steps = Stage.allCases
        let current = shown ?? selection
        let at = CGFloat(steps.firstIndex(of: current) ?? 0)
        HStack(spacing: 0) {
            ForEach(steps) { stage in
                let on = stage == current
                Button { go(stage) } label: {
                    Text(stage.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(on ? Theme.onInk : Theme.ink.opacity(hovered == stage ? 1 : 0.75))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? stage : (hovered == stage ? nil : hovered) }
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .background {
            GeometryReader { g in
                let w = g.size.width / CGFloat(max(1, steps.count))
                Capsule().fill(Theme.ink).frame(width: w).offset(x: at * w)
            }
        }
        .padding(2)
        .background(Capsule().fill(Theme.ink.opacity(0.1)))
        .animation(.spring(response: 0.36, dampingFraction: 1), value: current)
        .animation(.snappy(duration: 0.12), value: hovered)
        .onChange(of: selection) { _, now in
            DispatchQueue.main.asyncAfter(deadline: .now() + StepSlide.settle) { shown = now }
        }
        .onAppear { shown = selection }
    }
}

/// A small label chip (a story's desk, an extra's kind): the text colour on a faint wash of it.
struct Chip<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Capsule().fill(Theme.ink.opacity(0.1)))
    }
}

/// A second-rank action: white lettering in a hairline outline, which fills a little under the pointer and more
/// when pressed. For toolbar buttons, menus and the buttons inside a screen.
struct QuietStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var compact = false
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, enabled: enabled, compact: compact) }

    private struct Face: View {
        let configuration: Configuration
        let enabled: Bool
        let compact: Bool
        @State private var hovering = false
        var body: some View {
            configuration.label
                .font(compact ? .callout : .body)
                .foregroundStyle(Theme.ink.opacity(enabled ? 1 : 0.35))
                .padding(.horizontal, compact ? 9 : 11)
                .padding(.vertical, compact ? 3 : 4.5)
                .background(Capsule().fill(Theme.ink.opacity(!enabled ? 0 : configuration.isPressed ? 0.22 : hovering ? 0.12 : 0)))
                .overlay(Capsule().strokeBorder(Theme.ink.opacity(enabled ? (hovering ? 0.55 : 0.28) : 0.12), lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(.snappy(duration: 0.14), value: configuration.isPressed)
                .animation(.snappy(duration: 0.14), value: hovering)
        }
    }
}

extension View {
    /// A second-rank action, as `QuietStyle` draws it.
    func quiet(compact: Bool = false) -> some View { buttonStyle(QuietStyle(compact: compact)) }
    /// A menu drawn as a quiet button.
    func quietMenu(compact: Bool = false) -> some View { menuStyle(.button).buttonStyle(QuietStyle(compact: compact)) }
}

/// The line between one part of a window and the next.
struct Hairline: View {
    var body: some View { Rectangle().fill(Theme.ink.opacity(0.14)).frame(height: 1) }
}

/// A row that can be the chosen one: chosen, it's a solid white tile and everything on it turns to black; under the
/// pointer it lifts off the black a little.
struct SelectableRow<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Theme.ink : Theme.ink.opacity(hovering ? 0.09 : 0)))
                .environment(\.colorScheme, selected ? .light : .dark)      // on the white tile, the text colours are the light ones
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.16), value: selected)
        .animation(.snappy(duration: 0.1), value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Makes the window it's in black to its edges, the title bar included. Behind a window's content.
struct BlackWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let w = view.window, w.backgroundColor != .black else { return }
            w.backgroundColor = .black
            w.titlebarAppearsTransparent = true
        }
    }
}
