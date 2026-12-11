import SwiftUI
import AppKit

/// The slide from one step to the next (Setup, Edit, Compose), done with two pictures. The step on screen is
/// photographed just before it goes; the next one is built and laid out under that picture, then photographed too;
/// and the two pictures slide, one off and one on, as layers the system moves by itself. Building a step (the
/// pages, the editor's text) takes the main thread a moment, and a slide of the live views stuttered through it.
final class StepSlide {
    static let shared = StepSlide()
    /// How long the next step gets to build and lay itself out before the slide starts. The switcher's tile waits
    /// the same, so the two move together.
    static let settle = 0.06

    fileprivate weak var view: SlideView?
    private var run = 0

    /// Called just before the step changes.
    func begin(forward: Bool) {
        guard let view, let window = view.window, window.isVisible, view.bounds.width > 1 else { return }
        run += 1
        let mine = run
        view.clear()
        guard let old = view.photograph() else { return }
        view.cover(with: old.image)
        // the next step is built during the first wait (the main thread is busy with it, so the wait ends when it
        // is done), and is on screen a few frames after that
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.finish(mine, from: old.bits, forward: forward, tries: 45)
            }
        }
    }

    /// Photographs the next step and slides to it. A step is drawn over a few frames after it is built (the pages
    /// last), and something small on the old one may still change (a blinking caret), so the photograph is taken
    /// until it is clearly another screen and has stopped changing.
    private func finish(_ mine: Int, from old: Data, last: Data? = nil, forward: Bool, tries: Int) {
        guard mine == run, let view else { return }
        guard let new = view.photograph() else { view.clear(); return }
        let arrived = Self.difference(new.bits, old) > 0.004
        let settled = last.map { Self.difference(new.bits, $0) < 0.0005 } ?? false
        if tries > 0, !(arrived && settled) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
                self?.finish(mine, from: old, last: new.bits, forward: forward, tries: tries - 1)
            }
            return
        }
        guard arrived else { view.clear(); return }
        view.slide(to: new.image, forward: forward) { [weak self] in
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

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        stage.backgroundColor = NSColor.black.cgColor
        stage.masksToBounds = true
        stage.isHidden = true
        stage.addSublayer(old)
        stage.addSublayer(new)
        layer?.addSublayer(stage)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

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
            let a = CASpringAnimation(perceptualDuration: 0.36, bounce: 0)
            a.keyPath = "transform.translation.x"
            a.fromValue = from
            a.toValue = to
            a.duration = a.settlingDuration
            layer.add(a, forKey: "slide")
        }
        CATransaction.commit()
    }

    func clear() {
        still {
            old.removeAllAnimations(); new.removeAllAnimations()
            stage.isHidden = true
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
