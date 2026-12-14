import SwiftUI
import AppKit

// The fields of a story while other people are in it too: their words go in where they belong as they come, the caret
// and whatever is chosen here stay among the same words, and everybody else's caret shows where it is.

/// Which field of which story this is. A photo's are "caption:" and "credit:" and the photo's id, as in a browser.
struct FieldPlace: Equatable {
    var story: Article.ID
    var field: String

    /// What the field says in this version of its story; nil when it has no such field (the photo has gone).
    func text(in a: Article) -> [String]? {
        switch field {
        case "body": return a.body
        case "headline": return [a.headline]
        case "kicker": return [a.kicker]
        case "teaser": return [a.teaser]
        case "author": return [a.author]
        case "authorTitle": return [a.authorTitle]
        case "pullQuote": return [a.pullQuote]
        default:
            let p = field.split(separator: ":")
            guard p.count == 2, let photo = a.photos.first(where: { $0.id.uuidString == p[1].uppercased() }) else { return nil }
            return [p[0] == "caption" ? photo.caption : photo.credit]
        }
    }
}

/// Every field on the screen.
enum PeerFields {
    private static let all = NSHashTable<PeerTextView>.weakObjects()
    static func add(_ v: PeerTextView) { all.add(v) }
    static func redraw() { for v in all.allObjects where v.window != nil { v.carets.needsDisplay = true } }
    /// A letter is half typed (an accent, or Japanese being written): what's under it can't change yet.
    static var composing: Bool { (NSApp.keyWindow?.firstResponder as? PeerTextView)?.hasMarkedText() ?? false }
    /// The field the caret is in, and what's chosen there.
    static var chosen: (FieldPlace, NSRange)? {
        guard let v = (NSApp.keyWindow ?? NSApp.mainWindow)?.firstResponder as? PeerTextView, let p = v.place else { return nil }
        return (p, v.selectedRange())
    }
    /// Somebody else's change to the stories, put in at once: what's typed next is read off these fields.
    static func take(_ issue: Issue, writer: Int?) {
        for v in all.allObjects where v.window != nil {
            guard let p = v.place, let a = issue.articles.first(where: { $0.id == p.story }), let text = p.text(in: a) else { continue }
            v.writer = writer
            v.refill?(text)
            v.writer = nil
        }
        redraw()
    }
}

class PeerTextView: NSTextView {
    var place: FieldPlace? { didSet { if place != nil { PeerFields.add(self) } } }
    /// Shows this text instead, when it isn't what the field says already.
    var refill: (([String]) -> Void)?
    var writer: Int?
    private var before = ""
    lazy var carets: PeerCarets = { let v = PeerCarets(frame: bounds); v.field = self; v.autoresizingMask = [.width, .height]; addSubview(v); return v }()

    /// Puts `new` in place of what's here, changing only the words that differ.
    func rewrite(_ new: NSAttributedString) {
        guard let storage = textStorage else { return }
        let was = string, steps = Merge.textDiff(was, new.string), chosen = selectedRange()
        var at = 0, drop = 0, put = 0
        for s in steps { switch s { case .keep(let n): at = n; case .drop(let n): drop = n; case .put(let s): put = s.count } }
        storage.beginEditing()
        if drop > 0 || put > 0 { storage.replaceCharacters(in: NSRange(location: at, length: drop), with: new.attributedSubstring(from: NSRange(location: at, length: put))) }
        new.enumerateAttributes(in: NSRange(location: 0, length: new.length)) { a, r, _ in
            if !(storage.attributedSubstring(from: r).isEqual(to: new.attributedSubstring(from: r))) { storage.setAttributes(a, range: r) }
        }
        storage.endEditing()
        setSelectedRange(Self.moved(chosen, steps, within: storage.length))
        follow(steps)
        before = string
        needsDisplay = true
    }
    static func moved(_ r: NSRange, _ steps: [TextStep], within n: Int) -> NSRange {
        func point(_ p: Int) -> Int {
            var here = 0, out = p
            for s in steps {
                switch s {
                case .put(let x): if here < p { out += x.count }
                case .keep(let n): here += n
                case .drop(let n): if here < p { out -= min(n, p - here) }; here += n
                }
            }
            return out
        }
        let a = min(point(r.location), n), b = r.length > 0 ? min(point(NSMaxRange(r)), n) : a
        return NSRange(location: a, length: max(0, b - a))
    }
    /// The others' carets move along with the words, but for whoever wrote them, who says where they are.
    private func follow(_ steps: [TextStep]) {
        guard let place, !steps.isEmpty else { return }
        for i in LiveIssue.shared.peers.indices where LiveIssue.shared.peers[i].id != writer {
            guard let at = LiveIssue.shared.peers[i].at, at.story?.uppercased() == place.story.uuidString, at.field == place.field else { continue }
            let r = Self.moved(NSRange(location: at.index, length: at.length), steps, within: .max)
            LiveIssue.shared.peers[i].at?.index = r.location
            LiveIssue.shared.peers[i].at?.length = r.length
        }
        carets.needsDisplay = true
    }
    override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool { before = string; return super.shouldChangeText(in: range, replacementString: replacementString) }
    /// Words of one's own move them too. Called when the text has changed by typing.
    func typed() { follow(Merge.textDiff(before, string)); before = string }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if place != nil, !stillSelecting { LiveIssue.shared.moved() }
    }
    /// The field's own history counts letters, which means nothing once other people's are among them: the issue's is
    /// used instead, which takes back one's own.
    func history(_ typing: UndoManager) -> UndoManager? {
        guard place != nil, let store = CloudSync.shared.store, store.shared else { return typing }
        if allowsUndo { allowsUndo = false; typing.removeAllActions() }
        return store.undoManager
    }
}

/// Laid over a field: everybody else's carets and what they've chosen, with their names.
final class PeerCarets: NSView {
    weak var field: NSTextView?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override init(frame: NSRect) { super.init(frame: frame); clipsToBounds = false }
    required init?(coder: NSCoder) { nil }

    private var here: [Peer] {
        guard let p = (field as? PeerTextView)?.place else { return [] }
        return LiveIssue.shared.peers.filter { $0.at?.story?.uppercased() == p.story.uuidString && $0.at?.field == p.field }
    }
    override func draw(_ dirty: NSRect) {
        guard let field, let lm = field.layoutManager, let tc = field.textContainer else { return }
        let n = (field.string as NSString).length, origin = field.textContainerOrigin
        for p in here {
            guard let at = p.at else { continue }
            let i = min(max(at.index, 0), n), end = min(i + max(at.length, 0), n)
            p.color.setFill()
            if end > i {
                let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: i, length: end - i), actualCharacterRange: nil)
                lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { r, _ in
                    p.color.withAlphaComponent(0.28).setFill()
                    r.offsetBy(dx: origin.x, dy: origin.y).fill(using: .sourceOver)
                }
            }
            p.color.setFill()
            var r: NSRect
            if n == 0 { r = NSRect(x: 0, y: 0, width: 0, height: field.bounds.height) }
            else if i == n, lm.extraLineFragmentTextContainer != nil { r = lm.extraLineFragmentRect }
            else {
                let g = lm.glyphIndexForCharacter(at: min(i, n - 1))
                let line = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil), x = i == n ? lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).maxX : line.minX + lm.location(forGlyphAt: g).x
                r = NSRect(x: x, y: line.minY, width: 0, height: line.height)
            }
            r = r.offsetBy(dx: origin.x, dy: origin.y)
            NSRect(x: r.minX - 1, y: r.minY, width: 2, height: r.height).fill()
            let name = NSAttributedString(string: p.first, attributes: [.font: NSFont.systemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: NSColor.white]), size = name.size()
            let tag = NSRect(x: r.minX - 1, y: r.minY - size.height - 1, width: size.width + 10, height: size.height + 1)
            NSBezierPath(roundedRect: tag, xRadius: 3, yRadius: 3).fill()
            name.draw(at: NSPoint(x: tag.minX + 5, y: tag.minY))
        }
    }
}

/// Who else is in the issue, in the bar across the top.
struct PeerFaces: View {
    @State private var live = LiveIssue.shared
    var body: some View {
        if !live.faces.isEmpty {
            HStack(spacing: -6) {
                ForEach(live.faces) { p in
                    Text(p.initials).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color(nsColor: p.color)))
                        .overlay(Circle().strokeBorder(Theme.ground, lineWidth: 1.5))
                        .help(p.name)
                        .accessibilityLabel(p.name)
                }
            }
            .padding(.horizontal, 4)
        }
    }
}

/// What everybody else has chosen on a page.
struct PeerOutlines: View {
    @Environment(IssueStore.self) private var store
    @State private var live = LiveIssue.shared
    let index: Int
    let page: ComposedPage

    private func frame(_ item: String) -> CGRect? {
        let p = item.split(separator: ":")
        guard p.count == 2, let id = UUID(uuidString: String(p[1])), let l = store.issue.layout?.pages[safe: index] else { return nil }
        switch p[0] {
        case "block": return l.stories.first { $0.id == id }?.frame.rect
        case "inset": return page.insetFrames[id] ?? l.insets.first { $0.id == id }?.frame.rect
        default: return page.componentFrames[id] ?? l.components.first { $0.id == id }?.frame.rect
        }
    }
    var body: some View {
        let z = store.zoom, id = store.issue.layout?.pages[safe: index]?.id.uuidString
        ForEach(live.peers.filter { $0.at?.step == "pages" && $0.at?.page?.uppercased() == id && !($0.at?.items.isEmpty ?? true) }) { p in
            let frames = (p.at?.items ?? []).compactMap(frame)
            ForEach(Array(frames.enumerated()), id: \.offset) { i, r in
                Rectangle().strokeBorder(Color(nsColor: p.color), lineWidth: 2)
                    .overlay(alignment: .topLeading) {
                        if i == 0 {
                            Text(p.first).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 1.5)
                                .background(Color(nsColor: p.color), in: RoundedRectangle(cornerRadius: 3))
                                .fixedSize().offset(y: -17)
                        }
                    }
                    .frame(width: r.width * z, height: r.height * z)
                    .offset(x: r.minX * z, y: r.minY * z)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Everybody else's mouse on a page, in their colour and with their name, gliding from one place to the next.
struct PeerPointers: View {
    @Environment(IssueStore.self) private var store
    @State private var live = LiveIssue.shared
    let index: Int

    var body: some View {
        let z = store.zoom, id = store.issue.layout?.pages[safe: index]?.id.uuidString
        ZStack(alignment: .topLeading) {
            ForEach(live.peers.filter { live.spots[$0.id]?.page == id }) { p in
                if let s = live.spots[p.id] {
                    PeerArrow(name: p.first, color: Color(nsColor: p.color))
                        .modifier(Glide(x: s.x, y: s.y, zoom: z))
                        .animation(.linear(duration: 0.09), value: s)
                        .transition(.opacity)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Glides in the page's own points, so a change of zoom moves it at once.
    private struct Glide: ViewModifier, Animatable {
        var x: Double, y: Double, zoom: CGFloat
        var animatableData: AnimatablePair<Double, Double> { get { .init(x, y) } set { x = newValue.first; y = newValue.second } }
        func body(content: Content) -> some View { content.offset(x: x * zoom - 2, y: y * zoom - 1.5) }
    }
}

private struct PeerArrow: View {
    let name: String
    let color: Color
    var body: some View {
        ZStack(alignment: .topLeading) {
            let arrow = Path { p in
                p.move(to: CGPoint(x: 2, y: 1.5))
                for (x, y) in [(2, 15.7), (5.9, 12.1), (8.3, 17.7), (11, 16.5), (8.6, 11.1), (14, 10.8)] { p.addLine(to: CGPoint(x: x, y: y)) }
                p.closeSubpath()
            }
            arrow.fill(color)
            arrow.stroke(.white, style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
            Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(color, in: RoundedRectangle(cornerRadius: 7))
                .fixedSize().offset(x: 14, y: 16)
        }
        .frame(width: 18, height: 20, alignment: .topLeading)
        .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
    }
}
