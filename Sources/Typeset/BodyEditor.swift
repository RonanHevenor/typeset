import SwiftUI
import AppKit

/// The story body: a native text view set in Minion with the paper's indents (none on the first paragraph). Pasting keeps only italics/bold,
/// cleans quotes and dashes, and the content is stored as paragraphs with *italic* / **bold** markup.
struct BodyEditor: NSViewRepresentable {
    @Binding var paragraphs: [String]
    var placeholder: String
    var format: BodyFormat? = nil
    var place: FieldPlace? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> TypesetTextView {
        let tv = TypesetTextView(frame: .zero)
        tv.placeholder = placeholder
        tv.isRichText = true
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainerInset = .zero
        tv.isAutomaticQuoteSubstitutionEnabled = true
        tv.isAutomaticDashSubstitutionEnabled = true
        tv.isContinuousSpellCheckingEnabled = true
        tv.usesFindBar = true
        tv.typingAttributes = Markup.baseAttributes()
        tv.textStorage?.setAttributedString(Markup.attributed(paragraphs))
        tv.textStorage.map { Theme.indentParagraphs($0) }
        tv.delegate = context.coordinator
        context.coordinator.last = paragraphs
        format?.view = tv
        tv.place = place
        tv.refill = { [weak tv, weak c = context.coordinator] in if let tv { c?.fill(tv, $0) } }
        return tv
    }

    func updateNSView(_ tv: TypesetTextView, context: Context) {
        context.coordinator.parent = self
        if tv.place != place { tv.place = place }
        context.coordinator.fill(tv, paragraphs)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: TypesetTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
        tc.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        let h = ceil(lm.usedRect(for: tc).height) + 8
        return CGSize(width: width, height: max(h, 160))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: BodyEditor
        var last: [String] = []
        init(_ parent: BodyEditor) { self.parent = parent }

        /// The field's own undo history, for typing; the issue's history (every change, by pauses) is the window's.
        let typing = UndoManager()
        func undoManager(for view: NSTextView) -> UndoManager? { (view as? PeerTextView)?.history(typing) ?? typing }

        /// The text was changed from outside: its typing history no longer fits.
        func fill(_ tv: TypesetTextView, _ paragraphs: [String]) {
            guard paragraphs != last else { return }
            typing.removeAllActions()
            tv.rewrite(Markup.attributed(paragraphs))
            tv.textStorage.map { Theme.indentParagraphs($0) }
            last = paragraphs
            tv.invalidateIntrinsicContentSize()
        }

        func textDidChange(_ note: Notification) {
            guard let tv = note.object as? TypesetTextView, let storage = tv.textStorage else { return }
            Theme.indentParagraphs(storage)                         // the first paragraph flush, the rest indented
            let paras = Markup.paragraphs(from: storage)
            last = paras
            tv.typed()
            parent.paragraphs = paras
            tv.invalidateIntrinsicContentSize()
            tv.needsDisplay = true
        }
    }
}

/// The story's text view, for the buttons above it.
final class BodyFormat {
    weak var view: TypesetTextView?
}

final class TypesetTextView: PeerTextView {
    var placeholder = ""

    /// Format › Subhead: the paragraphs the selection touches become subheads (bold from end to end, set flush
    /// left), or plain text again.
    @objc func toggleSubhead(_ sender: Any?) {
        guard let storage = textStorage, storage.length > 0 else { return }
        let ns = storage.string as NSString
        var range = ns.paragraphRange(for: selectedRange())
        while range.length > 0, [0x0A, 0x0D, 0x2029].contains(Int(ns.character(at: NSMaxRange(range) - 1))) { range.length -= 1 }
        guard range.length > 0 else { return }
        // every paragraph in the selection already a subhead: back to plain
        var on = false
        ns.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, r, _, _ in
            if r.length > 0, !Markup.isSubhead(storage, range: r) { on = true }
        }
        setFaces(in: range) { italic, _ in (italic, on) }
    }

    @objc func toggleBold(_ sender: Any?) { toggle(bold: true) }
    @objc func toggleItalic(_ sender: Any?) { toggle(bold: false) }

    /// Bold or italic over the selection, or for what's typed next when nothing is selected.
    private func toggle(bold: Bool) {
        guard let storage = textStorage else { return }
        let range = selectedRange()
        if range.length == 0 {
            var (i, b) = Markup.traits(of: typingAttributes[.font] as? NSFont)
            if bold { b.toggle() } else { i.toggle() }
            typingAttributes[.font] = Theme.bodyFont(size: Theme.bodySize, italic: i, bold: b)
            return
        }
        let now = Markup.traits(of: storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
        let want = bold ? !now.1 : !now.0
        setFaces(in: range) { italic, wasBold in bold ? (italic, want) : (want, wasBold) }
    }

    private func setFaces(in range: NSRange, _ change: (_ italic: Bool, _ bold: Bool) -> (Bool, Bool)) {
        guard let storage = textStorage, shouldChangeText(in: range, replacementString: nil) else { return }
        var runs: [(NSRange, NSFont)] = []
        storage.enumerateAttribute(.font, in: range) { v, r, _ in
            let (i, b) = Markup.traits(of: v as? NSFont)
            let (italic, bold) = change(i, b)
            runs.append((r, Theme.bodyFont(size: Theme.bodySize, italic: italic, bold: bold)))
        }
        storage.beginEditing()
        for (r, f) in runs { storage.addAttribute(.font, value: f, range: r) }
        storage.endEditing()
        didChangeText()
    }

    /// Paste keeps only italics/bold and the text itself; everything is re-set in the house style.
    override func paste(_ sender: Any?) {
        let paras = SmartPaste.paragraphs(from: .general)
        guard !paras.isEmpty else { super.paste(sender); return }
        insertText(Markup.attributed(paras), replacementRange: selectedRange())
    }

    override func draw(_ rect: NSRect) {
        super.draw(rect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Theme.bodyFont(size: Theme.bodySize, italic: true),
            .foregroundColor: NSColor.placeholderTextColor,
            .paragraphStyle: Theme.bodyParagraphStyle(size: Theme.bodySize, first: true)
        ]
        NSAttributedString(string: placeholder, attributes: attrs).draw(in: bounds.insetBy(dx: textContainerInset.width, dy: textContainerInset.height))
    }
}
