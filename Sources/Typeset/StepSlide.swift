import SwiftUI
import AppKit

/// The slide from one step to the next (Setup, Edit, Compose), done with two pictures, as layers the system
/// moves by itself: building a step (the pages, the editor's text) takes the main thread a moment, and a slide of
/// the live views stuttered through it.
///
/// It starts at the click, with the tile in the switcher. The step being gone to slides on as the old one slides off, as a grey
/// picture of how it last looked (the plain ground, the first time), while the step itself is built under it; once
/// that is drawn, the colour comes in.
///
/// Setup and Edit have the same sidebar, so nothing slides between those two: the sidebar and the masthead at its top
/// stay where they are, and what is in them fades over.
final class StepSlide {
    static let shared = StepSlide()

    fileprivate weak var view: SlideView?
    private var run = 0
    /// Each step as it last looked, in grey.
    private var kept: [Stage: CGImage] = [:]

    /// Another issue, or the window's panes moved: the kept pictures no longer show what the steps look like.
    func forget() { kept = [:] }

    /// Called just before the step changes, never while it is changing (`IssueStore.turn`). `together` moves what moves
    /// with the slide (the tile in the switcher), in the same transaction, so the two set off and arrive as one.
    func begin(from: Stage, to: Stage, forward: Bool, together: @escaping () -> Void) {
        guard let view, let window = view.window, window.isVisible, view.bounds.width > 1, view.sliding || view.shown == from else { together(); return }
        run += 1
        let mine = run
        let size = view.pixels
        let picture = kept[to].flatMap { abs(CGFloat($0.width) - size.width) < 2 && abs(CGFloat($0.height) - size.height) < 2 ? $0 : nil }
        let onTheWay = view.sliding
        if onTheWay { view.takeOver() } else { view.cover() }         // mid-slide, it goes on from the picture there now
        // the colour may be there before the slide is over: the pictures go when both are done
        var left = 2
        let done = { [weak self] in
            left -= 1
            if left == 0, mine == self?.run { view.clear() }
        }
        if from != .pages, to != .pages { view.fade(to: picture, together: together, done: done) }
        else { view.slide(to: picture, forward: forward, together: together, done: done) }
        // the old step shows there itself until now: photographed with the slide already going, as the pages take a moment
        if !onTheWay, let old = view.photograph() {
            view.lay(old)
            kept[from] = Self.grey(old)
        }
        whenDrawn(mine, to) { view.colour(to: $0, done: done) }
    }

    /// Photographs a step once it is the one in the window (its view says so: `SlideView.shown`) and two looks at it
    /// are the same, since the pages are drawn over a few frames.
    private func whenDrawn(_ mine: Int, _ step: Stage, last: Data? = nil, tries: Int = 60, _ then: @escaping (CGImage) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            guard let self, mine == self.run, let view = self.view else { return }
            guard view.shown == step else {
                if tries > 0 { self.whenDrawn(mine, step, tries: tries - 1, then) } else { view.clear() }
                return
            }
            guard let now = view.photograph() else { view.clear(); return }
            let bits = now.dataProvider?.data as Data? ?? Data()
            if tries > 0, last.map({ Self.difference(bits, $0) < 0.0005 }) != true {
                self.whenDrawn(mine, step, last: bits, tries: tries - 1, then)
                return
            }
            then(now)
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

    /// A picture in grey.
    static func grey(_ image: CGImage) -> CGImage? {
        guard let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return c.makeImage()
    }
}

/// Behind the masthead at the top of the sidebar: where it is, for the fade between Setup and Edit.
struct Masthead: NSViewRepresentable {
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}

    final class Marker: NSView {
        static weak var current: Marker?
        override func viewDidMoveToWindow() { if window != nil { Self.current = self } }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Lies over the steps and shows nothing, except during a slide.
struct StepSlideHost: NSViewRepresentable {
    /// The step it lies over.
    let stage: Stage
    func makeNSView(context: Context) -> SlideView {
        let v = SlideView()
        StepSlide.shared.view = v
        return v
    }
    func updateNSView(_ view: SlideView, context: Context) { view.shown = stage }
}

final class SlideView: NSView {
    /// The step in the window behind this, as its views were last built.
    var shown: Stage?
    private(set) var sliding = false
    /// How big a photograph of it is.
    var pixels: CGSize { convertToBacking(bounds).size }
    private let stage = Pictures(), old = CALayer(), new = CALayer()
    /// The new step in its colours, coming in over its grey picture.
    private let coloured = CALayer()

    /// Left out of the photographs, without being taken off the screen: hidden for one, it blinked.
    private final class Pictures: CALayer {
        var photographing = false
        override func render(in context: CGContext) { if !photographing { super.render(in: context) } }
    }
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
        new.addSublayer(coloured)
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
    override func hitTest(_ point: NSPoint) -> NSView? { sliding ? self : nil }
    override func mouseDown(with event: NSEvent) { showLoading() }
    override func rightMouseDown(with event: NSEvent) { showLoading() }
    override func scrollWheel(with event: NSEvent) { showLoading() }

    /// The pictures go grey and dim, with "Loading" over them, until the step is there.
    private func showLoading() {
        guard sliding, dim.isHidden else { return }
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
    func photograph() -> CGImage? {
        guard let content = window?.contentView else { return nil }
        stage.photographing = true
        defer { stage.photographing = false }
        let rect = convert(bounds, to: content)
        guard rect.width > 1, rect.height > 1, let rep = content.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        content.cacheDisplay(in: rect, to: rep)
        return rep.cgImage
    }

    /// The picture that was sliding on is now the one to leave from.
    func takeOver() {
        let picture = coloured.contents ?? new.contents ?? ((new.backgroundColor?.alpha ?? 1) < 1 ? old.contents : nil)        // a step only dimmed is still the old one's
        still {
            stage.backgroundColor = NSColor.black.cgColor
            old.removeAllAnimations(); new.removeAllAnimations()
            old.setAffineTransform(.identity)
            old.contents = picture
            new.contents = nil
            coloured.removeAllAnimations()
            coloured.contents = nil
            dim.isHidden = true
            old.filters = nil; new.filters = nil
        }
    }

    /// Ready to slide, with the step itself showing through until its picture is laid there (`lay`).
    func cover() {
        empty()
        sliding = true
        still {
            stage.opacity = 1
            stage.frame = bounds
            stage.backgroundColor = nil
            old.setAffineTransform(.identity)           // before its frame: the last slide left it moved off
            new.setAffineTransform(.identity)
            old.frame = bounds
            old.contents = nil
            new.contents = nil
            stage.isHidden = false
        }
    }

    /// `image`: nil slides the plain ground on, for a step there is no picture of yet.
    func slide(to image: CGImage?, forward: Bool, together: () -> Void, done: @escaping () -> Void) {
        let w = bounds.width * (forward ? 1 : -1)
        started = CACurrentMediaTime()
        away = -w
        // the old step's own layers go, until its picture is there to go in their place
        let going = stage.backgroundColor == nil ? live() : [old]
        still {
            new.setAffineTransform(.identity)
            new.frame = bounds
            new.contents = image
            new.backgroundColor = NSColor.black.cgColor
            new.mask = nil
            if going.first === old { old.setAffineTransform(CGAffineTransform(translationX: away, y: 0)) }
        }
        together()
        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        for l in going { move(l, from: 0, to: away) }
        move(new, from: w, to: 0)
        CATransaction.commit()
        // sent to the window server now, not at the end of this turn of the run loop: the slide runs there while the
        // main thread builds the step
        CATransaction.flush()
    }

    /// The new step fades in over the old one, all but the masthead, which the two have in the same place. `image`: nil
    /// dims the old step, for one there is no picture of yet.
    func fade(to image: CGImage?, together: () -> Void, done: @escaping () -> Void) {
        started = CACurrentMediaTime()
        away = 0
        still {
            new.setAffineTransform(.identity)
            new.frame = bounds
            new.contents = image
            new.backgroundColor = NSColor.black.withAlphaComponent(image == nil ? 0.35 : 1).cgColor
            if let masthead = Masthead.Marker.current, masthead.window === window {
                let hole = CAShapeLayer(), path = CGMutablePath()
                path.addRect(bounds)
                path.addRect(convert(masthead.bounds, from: masthead).intersection(bounds))
                hole.frame = bounds
                hole.path = path
                hole.fillRule = .evenOdd
                new.mask = hole
            }
        }
        together()
        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0
        a.toValue = 1
        a.duration = 0.3
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        new.add(a, forKey: "slide")
        CATransaction.commit()
        CATransaction.flush()
    }

    /// The old step's picture takes the place of the step itself, as far along as that had got.
    func lay(_ image: CGImage) {
        still {
            old.contents = image
            old.setAffineTransform(CGAffineTransform(translationX: away, y: 0))
            move(old, from: 0, to: away)
            stage.backgroundColor = NSColor.black.cgColor
        }
    }

    private var started = 0.0, away: CGFloat = 0

    private func move(_ layer: CALayer, from: CGFloat, to: CGFloat) {
        let a = CASpringAnimation(perceptualDuration: 0.34, bounce: 0)
        a.keyPath = "transform.translation.x"
        a.fromValue = from
        a.toValue = to
        a.duration = min(a.settlingDuration, 0.5)
        a.beginTime = layer.convertTime(started, from: nil)
        a.fillMode = .both
        layer.add(a, forKey: "slide")
    }

    /// The layers of what lies under this view: its neighbours in the window, or its container's.
    private func live() -> [CALayer] {
        var view: NSView = self
        while let up = view.superview, let all = up.layer?.sublayers {
            let area = convert(bounds, to: up).insetBy(dx: -0.5, dy: -0.5)
            let others = all.filter { $0 !== view.layer && !$0.isHidden && $0.frame.width > 0 && area.contains($0.frame) }           // not the hairline above
            if !others.isEmpty { return others }
            if up === window?.contentView { break }
            view = up
        }
        return []
    }

    /// The grey picture turns into the step as it really is.
    func colour(to image: CGImage, done: @escaping () -> Void) {
        still {
            coloured.frame = new.bounds
            coloured.contents = image
            coloured.opacity = 1
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0
        a.toValue = 1
        a.duration = 0.3
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        coloured.add(a, forKey: "colour")
        CATransaction.commit()
    }

    /// The pictures go from over the step itself, softly: a photograph isn't drawn quite as the window is.
    func clear() {
        sliding = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in if let self, !self.sliding { self.empty() } }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1
        a.toValue = 0
        a.duration = 0.15
        stage.add(a, forKey: "going")
        CATransaction.setDisableActions(true)
        stage.opacity = 0
        CATransaction.commit()
    }

    private func empty() {
        still {
            for l in [stage, old, new, coloured] { l.removeAllAnimations() }
            stage.isHidden = true
            dim.isHidden = true
            old.filters = nil; new.filters = nil
            old.contents = nil; new.contents = nil; coloured.contents = nil
            new.mask = nil
        }
    }

    private func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
