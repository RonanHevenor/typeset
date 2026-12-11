import AppKit

/// The sizes ads are sold in: parts of the page's live area, cut in halves across and down with a gutter between.
enum AdSize: String, CaseIterable, Identifiable {
    case full, half, quarter, eighth, sixteenth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .full: "Full Page"
        case .half: "1/2 Page"
        case .quarter: "1/4 Page"
        case .eighth: "1/8 Page"
        case .sixteenth: "1/16 Page"
        }
    }

    /// The room ads share: the page between its margins, under the folio.
    static var live: CGSize { CGSize(width: HouseStyle.liveWidth, height: HouseStyle.bottom - HouseStyle.insideTop) }

    /// One of `n` equal parts of a length, with a gutter between the parts.
    private static func part(_ length: CGFloat, _ n: Int) -> CGFloat { (length - CGFloat(n - 1) * HouseStyle.gutter) / CGFloat(n) }

    /// The shapes this size comes in, the usual one first: a quarter page is half the width by half the height,
    /// or a strip across the page a quarter of its height.
    var boxes: [CGSize] {
        let l = Self.live
        func box(_ across: Int, _ down: Int) -> CGSize { CGSize(width: Self.part(l.width, across), height: Self.part(l.height, down)) }
        switch self {
        case .full: return [box(1, 1)]
        case .half: return [box(1, 2), box(2, 1)]
        case .quarter: return [box(2, 2), box(1, 4)]
        case .eighth: return [box(2, 4), box(4, 2), box(1, 8)]
        case .sixteenth: return [box(4, 4), box(2, 8)]
        }
    }

    /// The shape of this size an ad of these proportions (width over height) fills most of.
    func box(aspect: CGFloat) -> CGSize {
        func filled(_ b: CGSize) -> CGFloat { let a = b.width / b.height; return min(a, aspect) / max(a, aspect) }
        return boxes.max { filled($0) < filled($1) - 0.0001 } ?? boxes[0]
    }

    /// The size an ad of these proportions runs at in this size: fitted whole inside that shape.
    func size(aspect: CGFloat) -> CGSize {
        let b = box(aspect: aspect)
        return Composer.fitted(CGSize(width: aspect, height: 1), in: CGRect(origin: .zero, size: b)).size
    }

    /// The size whose shape this is, within a few percent either way.
    static func matching(_ s: CGSize, tolerance: CGFloat = 0.06) -> (size: AdSize, box: CGSize)? {
        for size in allCases {
            for b in size.boxes where abs(s.width - b.width) <= b.width * tolerance && abs(s.height - b.height) <= b.height * tolerance {
                return (size, b)
            }
        }
        return nil
    }

    /// The size an ad that takes up `s` on the page is running at, if it's one of them. An ad can come out the
    /// same in two sizes (a quarter-page ad set in half a page is no bigger): it's the one it fills most of.
    static func named(_ s: CGSize, aspect: CGFloat) -> AdSize? {
        allCases.filter { size in
            let t = size.size(aspect: aspect)
            return abs(t.width - s.width) < 3 && abs(t.height - s.height) < 3
        }.max { a, b in
            func filled(_ z: AdSize) -> CGFloat { let x = z.box(aspect: aspect); return s.width * s.height / (x.width * x.height) }
            return filled(a) < filled(b)
        }
    }

    // MARK: the file's own size

    /// How big the file says it is, in points: a PDF's page, or a picture's pixels at the resolution it carries.
    static func natural(_ url: URL) -> (size: CGSize, pixels: CGSize?)? {
        if url.pathExtension.lowercased() == "pdf" {
            guard let doc = CGPDFDocument(url as CFURL), let page = doc.page(at: 1) else { return nil }
            var box = page.getBoxRect(.cropBox)
            if box.isEmpty { box = page.getBoxRect(.mediaBox) }
            let turned = page.rotationAngle % 180 != 0
            let s = turned ? CGSize(width: box.height, height: box.width) : box.size
            return s.width > 0 && s.height > 0 ? (s, nil) : nil
        }
        guard let rep = NSImageRep(contentsOf: url), rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return nil }
        let px = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        return (rep.size.width > 0 && rep.size.height > 0 ? rep.size : px, px)
    }

    /// The size an ad file should run at, read from the file. A file made at one of the sizes ads are sold in runs
    /// at that size; one made at some other size that fits the page runs at its own size. A picture that carries no
    /// real resolution (it would be feet across at screen resolution) is read at print resolutions instead. Nil
    /// when the file can't be read or says nothing useful: the ad then runs by columns, at its proportions.
    static func auto(for url: URL) -> (size: CGSize, named: AdSize?)? {
        guard let n = natural(url) else { return nil }
        var readings = [n.size]
        if let px = n.pixels {
            for dpi: CGFloat in [300, 150, 600, 200, 72] { readings.append(CGSize(width: px.width * 72 / dpi, height: px.height * 72 / dpi)) }
        }
        for r in readings { if let m = matching(r) { return (m.box, m.size) } }
        let l = live
        for r in readings where r.width <= l.width + 2 && r.height <= l.height + 2 && r.width >= 100 && r.height >= 60 {
            return (r, nil)
        }
        return nil
    }
}
