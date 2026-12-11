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

/// The delta and "Typeset", in the text colour.
struct Wordmark: View {
    var size: CGFloat = 28
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size * 0.22) {
            DeltaMark()
                .fill(Theme.ink, style: FillStyle(eoFill: true))
                .frame(width: size * 0.84, height: size * 0.72)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
            Text("Typeset")
                .font(Theme.wordmark(size))
                .tracking(-0.02 * size)
                .foregroundStyle(Theme.ink)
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

/// The Sync & Priority · Edit · Compose switcher: the current step a solid tile that slides to the one chosen.
struct StepSwitcher: View {
    let selection: Stage
    let go: (Stage) -> Void
    @Namespace private var tile
    @State private var hovered: Stage?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Stage.allCases) { stage in
                let on = stage == selection
                Button { go(stage) } label: {
                    Text(stage.title)
                        .font(.body.weight(on ? .semibold : .regular))
                        .foregroundStyle(on ? AnyShapeStyle(Theme.onInk) : AnyShapeStyle(.primary))
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity)
                        .background {
                            if on { Capsule().fill(Theme.ink).matchedGeometryEffect(id: "tile", in: tile) }
                            else if hovered == stage { Capsule().fill(Color.primary.opacity(0.08)) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? stage : (hovered == stage ? nil : hovered) }
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .animation(.snappy(duration: 0.28), value: selection)
        .animation(.snappy(duration: 0.12), value: hovered)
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
