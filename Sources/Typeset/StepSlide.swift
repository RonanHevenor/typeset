import SwiftUI
import AppKit

/// The slide from one step to the next (Setup, Edit, Compose), done with two pictures, as layers the system
/// moves by itself: building a step (the pages, the editor's text) takes the main thread a moment, and a slide of
/// the live views stuttered through it.
///
/// The step on screen is photographed just before it goes, and that picture is kept. Going to a step that has
/// been seen before, its kept picture slides in at once, while the step itself is built under it; when the step
/// is drawn, the picture gives way to it. The first time a step is opened there is no picture of it yet: it is
/// built and drawn under the old step's picture, photographed, and then the two slide.
final class StepSlide {
    static let shared = StepSlide()

    fileprivate weak var view: SlideView?
    private var run = 0
    /// Each step as it last looked, and how big the window was then.
    private var kept: [Stage: CGImage] = [:]

    /// Another issue, or the window's panes moved: the kept pictures no longer show what the steps look like.
    func forget() { kept = [:] }

    /// Called just before the step changes.
    func begin(from: Stage, to: Stage, forward: Bool) {
        guard let view, let window = view.window, window.isVisible, view.bounds.width > 1 else { return }
        run += 1
        let mine = run
        view.clear()
        guard let old = view.photograph() else { return }
        kept[from] = old.image
        view.cover(with: old.image)
        if let picture = kept[to], picture.width == old.image.width, picture.height == old.image.height {
            // seen before: slide to its picture now, and to the step itself once it is drawn
            view.slide(to: picture, forward: forward) { [weak self] in
                self?.reveal(mine, to, from: old.bits, tries: 45)
            }
            return
        }
        // the next step is built during the first wait (the main thread is busy with it, so the wait ends when it
        // is done), and is on screen a few frames after that
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
            self?.finish(mine, to, from: old.bits, forward: forward, tries: 45)
        }
    }

    /// Photographs the next step and slides to it. A step is drawn over a few frames after it is built (the pages
    /// last), and something small on the old one may still change (a blinking caret), so the photograph is taken
    /// until it is clearly another screen and has stopped changing.
    private func finish(_ mine: Int, _ to: Stage, from old: Data, last: Data? = nil, forward: Bool, tries: Int) {
        guard mine == run, let view else { return }
        guard let new = view.photograph() else { view.clear(); return }
        let arrived = Self.difference(new.bits, old) > 0.004
        let settled = last.map { Self.difference(new.bits, $0) < 0.0005 } ?? false
        if tries > 0, !(arrived && settled) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
                self?.finish(mine, to, from: old, last: new.bits, forward: forward, tries: tries - 1)
            }
            return
        }
        guard arrived else { view.clear(); return }
        kept[to] = new.image
        view.slide(to: new.image, forward: forward) { [weak self] in
            if mine == self?.run { view.clear() }
        }
    }

    /// After a slide to a kept picture: once the step itself is drawn and still, the picture gives way to it.
    private func reveal(_ mine: Int, _ to: Stage, from old: Data, last: Data? = nil, tries: Int) {
        guard mine == run, let view else { return }
        guard let new = view.photograph() else { view.clear(); return }
        let arrived = Self.difference(new.bits, old) > 0.004
        let settled = last.map { Self.difference(new.bits, $0) < 0.0005 } ?? false
        if tries > 0, !(arrived && settled) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
                self?.reveal(mine, to, from: old, last: new.bits, tries: tries - 1)
            }
            return
        }
        kept[to] = new.image
        view.settle(on: new.image) { [weak self] in
            if mine == self?.run { view.clear() }
        }
    }

    /// How much of one picture differs from another, from 0 to 1, by a sample of their bytes.
    static func difference(_ a: Data, _ b: Data) -> Double {
        guard a.count == b.count, a.count > 0 else { return 1 }
        var differ = 0, seen = 0
        a.withUnsafeBytes { (pa: UnsafeRawBufferPointer) in
            b.withUnsafeBytes { (pb: UnsafeRawBufferPointer) in
                var i = 0
                while i < pa.count { if pa[i] != pb[i] { differ += 1 }; seen += 1; i += 61 }
            }
        }
        return Double(differ) / Double(seen)
    }
}

/// Lies over the steps and shows nothing, except during a slide.
struct StepSlideHost: NSViewRepresentable {
    func makeNSView(context: Context) -> SlideView {
        let v = SlideView()
        StepSlide.shared.view = v
        return v
    }
    func updateNSView(_ view: SlideView, context: Context) {}
}

final class SlideView: NSView {
    private let stage = CALayer(), old = CALayer(), new = CALayer()
    /// Over the pictures when someone clicks before the step is ready: a dim, and the word.
    private let dim = CALayer(), word = CATextLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        stage.backgroundColor = NSColor.black.cgColor
        stage.masksToBounds = true
        stage.isHidden = true
        stage.addSublayer(old)
        stage.addSublayer(new)
        layerUsesCoreImageFilters = true
        dim.backgroundColor = NSColor.black.withAlphaComponent(0.68).cgColor
        dim.isHidden = true
        word.string = "Loading"
        word.font = NSFont.systemFont(ofSize: 30, weight: .semibold)
        word.fontSize = 30
        word.foregroundColor = NSColor.white.cgColor
        word.alignmentMode = .center
        dim.addSublayer(word)
        stage.addSublayer(dim)
        layer?.addSublayer(stage)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// While a picture stands in for a step that isn't ready, clicks stop here (and say so); otherwise they pass.
    override func hitTest(_ point: NSPoint) -> NSView? { stage.isHidden ? nil : self }
    override func mouseDown(with event: NSEvent) { showLoading() }
    override func rightMouseDown(with event: NSEvent) { showLoading() }
    override func scrollWheel(with event: NSEvent) { showLoading() }

    /// The pictures go grey and dim, with "Loading" over them, until the step is there.
    private func showLoading() {
        guard !stage.isHidden, dim.isHidden else { return }
        let grey = CIFilter(name: "CIColorControls")
        grey?.setValue(0, forKey: kCIInputSaturationKey)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        old.filters = grey.map { [$0] }
        new.filters = grey.map { [$0] }
        dim.frame = stage.bounds
        word.contentsScale = window?.backingScaleFactor ?? 2
        word.frame = CGRect(x: 0, y: stage.bounds.midY - 20, width: stage.bounds.width, height: 40)
        dim.isHidden = false
        CATransaction.commit()
        CATransaction.flush()
    }

    /// What is on screen behind this view, without the slide's own pictures.
    func photograph() -> (image: CGImage, bits: Data)? {
        guard let content = window?.contentView else { return nil }
        let was = stage.isHidden
        stage.isHidden = true
        defer { stage.isHidden = was }
        let rect = convert(bounds, to: content)
        guard rect.width > 1, rect.height > 1, let rep = content.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        content.cacheDisplay(in: rect, to: rep)
        guard let image = rep.cgImage, let bytes = rep.bitmapData else { return nil }
        return (image, Data(bytes: bytes, count: rep.bytesPerRow * rep.pixelsHigh))
    }

    func cover(with image: CGImage) {
        still {
            stage.frame = bounds
            old.setAffineTransform(.identity)           // before its frame: the last slide left it moved off
            new.setAffineTransform(.identity)
            old.frame = bounds
            old.contents = image
            new.contents = nil
            stage.isHidden = false
        }
    }

    func slide(to image: CGImage, forward: Bool, done: @escaping () -> Void) {
        let w = bounds.width * (forward ? 1 : -1)
        still {
            new.setAffineTransform(.identity)
            new.frame = bounds
            new.contents = image
            old.setAffineTransform(CGAffineTransform(translationX: -w, y: 0))
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        for (layer, from, to) in [(old, 0, -w), (new, w, 0)] {
            let a = CASpringAnimation(perceptualDuration: 0.34, bounce: 0)
            a.keyPath = "transform.translation.x"
            a.fromValue = from
            a.toValue = to
            a.duration = min(a.settlingDuration, 0.5)
            layer.add(a, forKey: "slide")
        }
        CATransaction.commit()
        // sent to the window server now, not at the end of this turn of the run loop: the slide runs there while the
        // main thread builds the step
        CATransaction.flush()
    }

    /// The picture that slid in gives way to the step as it really is, in a short fade where the two differ.
    func settle(on image: CGImage, done: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.12
        new.add(fade, forKey: "settle")
        new.contents = image
        CATransaction.commit()
    }

    func clear() {
        still {
            old.removeAllAnimations(); new.removeAllAnimations()
            stage.isHidden = true
            dim.isHidden = true
            old.filters = nil; new.filters = nil
            old.contents = nil; new.contents = nil
        }
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
