import AppKit

/// Writes a composed issue as an IDML package (InDesign Markup Language): the open, documented interchange format
/// InDesign opens directly and saves as .indd. Each page becomes a spread. Every story block becomes a text frame
/// threaded through the story's blocks in reading order, set on a baseline grid at the story's leading, with the
/// headline, byline and jump line as frames of their own. Pictures go inside the package, embedded the way
/// InDesign embeds a link (the file's bytes, base64, in the image element), or as linked files in a Links folder
/// beside it. The copyfit travels with the text: a story's uniform setting as tracking, scaling, leading and
/// word-spacing overrides on its paragraphs, and each run set on its own as tracking on that run.
/// The package skeleton (document preferences, swatches, the font list, the empty master) comes from templates in
/// Resources/IDML, taken from the paper's own InDesign file, so the parts InDesign is fussy about are its own.
enum IDMLExport {
    enum Failure: Error, CustomStringConvertible {
        case noLayout, template(String), zip(String)
        var description: String {
            switch self {
            case .noLayout: "the issue has no pages"
            case .template(let n): "missing IDML template \(n)"
            case .zip(let m): "zip failed: \(m)"
            }
        }
    }

    /// Writes `url` (an .idml file); with `embedImages` false, a Links folder beside it holds the pictures instead.
    /// Returns the package's URL.
    @discardableResult
    static func write(_ issue: Issue, pages: [ComposedPage], composer: Composer, to url: URL, embedImages: Bool = true) throws -> URL {
        guard let w = IDMLWriter(issue: issue, pages: pages, composer: composer, package: url, embed: embedImages) else { throw Failure.noLayout }
        try w.build()
        return try w.package()
    }

    /// The template files InDesign wrote, used as they are.
    static func template(_ name: String) throws -> String {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("IDML").appendingPathComponent(name),
              let s = try? String(contentsOf: url, encoding: .utf8) else { throw Failure.template(name) }
        return s
    }
}

private final class IDMLWriter {
    let issue: Issue
    let pages: [ComposedPage]
    let composer: Composer
    let layout: IssueLayout
    let articles: [Article.ID: Article]
    let extras: [Extra.ID: Extra]
    let packageURL: URL
    let linksDir: URL
    let embed: Bool

    private var counter = 0
    private var stories: [(id: String, xml: String)] = []
    private var spreads: [(id: String, pageID: String, xml: String)] = []

    /// A picture file the package links to, copied into Links/.
    struct Link {
        var name: String; var url: URL; var bounds: CGSize; var ppi: CGFloat?; var bytes: Int; var isPDF: Bool; var data: Data?
        var ext: String                 // the format InDesign gets: the file's own, or what it was converted to
        var converted = false           // HEIC, WebP and the like are written as JPEG or PNG
    }
    /// Formats InDesign places as they are. Anything else NSImage can read is converted on the way out.
    static let placeable: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff", "gif", "pdf"]
    private var links: [String: Link] = [:]
    private var linkNames: Set<String> = []

    init?(issue: Issue, pages: [ComposedPage], composer: Composer, package: URL, embed: Bool) {
        guard let layout = issue.layout, layout.pages.count == pages.count else { return nil }
        self.issue = issue; self.pages = pages; self.composer = composer; self.layout = layout; self.embed = embed
        articles = Dictionary(issue.articles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        extras = Dictionary(issue.extras.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        packageURL = package
        linksDir = package.deletingLastPathComponent().appendingPathComponent("Links", isDirectory: true)
    }

    // MARK: ids, numbers, text

    private func id() -> String { counter += 1; return "g" + String(counter, radix: 16) }

    /// A number as IDML writes it: up to four decimals, no trailing zeros.
    private func f(_ v: CGFloat) -> String {
        var s = String(format: "%.4f", Double(v))
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        if s == "-0" { s = "0" }
        return s
    }

    private func esc(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\n", "\r", "\u{2028}", "\u{2029}": out += " "
            default:
                if u.value < 0x20 && u != "\t" { continue }
                out.unicodeScalars.append(u)
            }
        }
        return out
    }

    // spread coordinates have their origin at the page's centre
    private var ox: CGFloat { HouseStyle.page.width / 2 }
    private var oy: CGFloat { HouseStyle.page.height / 2 }
    private func at(_ r: CGRect) -> String { "1 0 0 1 \(f(r.minX - ox)) \(f(r.minY - oy))" }

    private func point(_ x: CGFloat, _ y: CGFloat) -> String {
        let p = "\(f(x)) \(f(y))"
        return "<PathPointType Anchor=\"\(p)\" LeftDirection=\"\(p)\" RightDirection=\"\(p)\" />"
    }

    private func rectPath(_ w: CGFloat, _ h: CGFloat) -> String {
        "<Properties><PathGeometry><GeometryPathType PathOpen=\"false\"><PathPointArray>"
            + point(0, 0) + point(0, h) + point(w, h) + point(w, 0)
            + "</PathPointArray></GeometryPathType></PathGeometry></Properties>"
    }

    private func wrapXML(_ mode: String, _ top: CGFloat = 0, _ left: CGFloat = 0, _ bottom: CGFloat = 0, _ right: CGFloat = 0, side: String = "BothSides") -> String {
        "<TextWrapPreference Inverse=\"false\" ApplyToMasterPageOnly=\"false\" TextWrapSide=\"\(side)\" TextWrapMode=\"\(mode)\">"
            + "<Properties><TextWrapOffset Top=\"\(f(top))\" Left=\"\(f(left))\" Bottom=\"\(f(bottom))\" Right=\"\(f(right))\" /></Properties>"
            + "</TextWrapPreference>"
    }

    /// The wrap body text keeps around a picture, its caption or a pull quote (`Composer.wrap`).
    private var pictureWrap: Wrap { Wrap(mode: "BoundingBoxTextWrap", top: 8, left: HouseStyle.gutter, bottom: 10, right: HouseStyle.gutter) }
    struct Wrap { var mode: String; var top: CGFloat = 0; var left: CGFloat = 0; var bottom: CGFloat = 0; var right: CGFloat = 0; var side = "BothSides" }

    /// The body columns on the page being written, for fitting wraps to Typeset's rules.
    private var pageColumns: [CGRect] = []

    /// A wrap as InDesign must have it to leave the lines Typeset leaves.
    /// InDesign tests a line as the strip one leading tall ending at its baseline; Typeset as the same strip starting
    /// at the line's first-baseline offset above it, which ends about 3 pt below the baseline. The same obstacle
    /// therefore sits 3 pt higher for InDesign. And where a picture leaves less than half a column beside it, Typeset
    /// moves the line below rather than set a sliver; InDesign would set it, so the wrap covers the sliver.
    /// Text goes on the larger side only, as Typeset sets a line in the widest free span.
    private func fitted(_ wrap: Wrap, around r: CGRect) -> Wrap {
        var w = wrap
        w.top += slugShift
        w.bottom = max(0, w.bottom - slugShift)
        guard w.mode == "BoundingBoxTextWrap" else { return w }
        w.side = "LargestArea"
        let o = CGRect(x: r.minX - w.left, y: r.minY - w.top, width: r.width + w.left + w.right, height: r.height + w.top + w.bottom)
        for c in pageColumns where o.minX < c.maxX - 0.5 && o.maxX > c.minX + 0.5 && o.minY < c.maxY && o.maxY > c.minY {
            let free = max(o.minX - c.minX, c.maxX - o.maxX, 0)
            if free < c.width * 0.5 {
                if o.minX > c.minX { w.left += o.minX - c.minX }
                if o.maxX < c.maxX { w.right += c.maxX - o.maxX }
            }
        }
        return w
    }

    /// How far below its baseline Typeset's line strip reaches: the leading less the first-baseline offset.
    private var slugShift: CGFloat { HouseStyle.leading - bodyBaseline(leading: HouseStyle.leading) }

    private let common = "Visible=\"true\" Name=\"$ID/\" ItemLayer=\"ucc\" Locked=\"false\" LocalDisplaySetting=\"Default\""

    // MARK: page items

    private func fillRect(_ r: CGRect, color: String) -> String {
        "<Rectangle Self=\"\(id())\" ContentType=\"Unassigned\" StoryTitle=\"$ID/\" \(common) FillColor=\"\(color)\" StrokeWeight=\"0\" StrokeColor=\"Swatch/None\" "
            + "AppliedObjectStyle=\"ObjectStyle/$ID/[Normal Graphics Frame]\" ItemTransform=\"\(at(r))\">"
            + rectPath(r.width, r.height) + wrapXML("None") + "</Rectangle>"
    }

    private func line(from a: CGPoint, to b: CGPoint, weight: CGFloat) -> String {
        "<GraphicLine Self=\"\(id())\" ContentType=\"Unassigned\" \(common) FillColor=\"Swatch/None\" StrokeColor=\"Color/Black\" StrokeWeight=\"\(f(weight))\" "
            + "AppliedObjectStyle=\"ObjectStyle/$ID/[Normal Graphics Frame]\" ItemTransform=\"1 0 0 1 \(f(a.x - ox)) \(f(a.y - oy))\">"
            + "<Properties><PathGeometry><GeometryPathType PathOpen=\"true\"><PathPointArray>"
            + point(0, 0) + point(b.x - a.x, b.y - a.y)
            + "</PathPointArray></GeometryPathType></PathGeometry></Properties>" + wrapXML("None") + "</GraphicLine>"
    }

    struct Frame {
        var rect: CGRect
        var story: String
        var prev = "n", next = "n"
        var columns = 1
        var firstBaseline: CGFloat
        var inset: CGFloat = 0
        var ignoreWrap = true
        var wrap: Wrap?
        var grid: CGFloat?           // a baseline grid of its own: this increment, starting at the first baseline
        var stroke: CGFloat = 0
        var id: String?
    }

    private func textFrame(_ fr: Frame) -> String {
        let r = fr.rect
        let colW = (r.width - CGFloat(fr.columns - 1) * HouseStyle.gutter) / CGFloat(fr.columns)
        let stroke = fr.stroke > 0
            ? "StrokeWeight=\"\(f(fr.stroke))\" StrokeColor=\"Color/Black\" StrokeAlignment=\"InsideAlignment\""
            : "StrokeWeight=\"0\" StrokeColor=\"Swatch/None\""
        var x = "<TextFrame Self=\"\(fr.id ?? id())\" ParentStory=\"\(fr.story)\" PreviousTextFrame=\"\(fr.prev)\" NextTextFrame=\"\(fr.next)\" ContentType=\"TextType\" "
            + "\(common) FillColor=\"Swatch/None\" \(stroke) AppliedObjectStyle=\"ObjectStyle/$ID/[Normal Text Frame]\" ItemTransform=\"\(at(r))\">"
        x += rectPath(r.width, max(1, r.height))
        x += "<TextFramePreference TextColumnCount=\"\(fr.columns)\" TextColumnGutter=\"\(f(HouseStyle.gutter))\" TextColumnFixedWidth=\"\(f(colW))\" UseFixedColumnWidth=\"false\" "
            + "FirstBaselineOffset=\"FixedHeight\" MinimumFirstBaselineOffset=\"\(f(fr.firstBaseline))\" VerticalJustification=\"TopAlign\" IgnoreWrap=\"\(fr.ignoreWrap)\">"
            + "<Properties><InsetSpacing type=\"list\">" + String(repeating: "<ListItem type=\"unit\">\(f(fr.inset))</ListItem>", count: 4) + "</InsetSpacing></Properties>"
            + "</TextFramePreference>"
        if let g = fr.grid {
            x += "<BaselineFrameGridOption UseCustomBaselineFrameGrid=\"true\" StartingOffsetForBaselineFrameGrid=\"\(f(fr.firstBaseline))\" "
                + "BaselineFrameGridRelativeOption=\"TopOfInset\" BaselineFrameGridIncrement=\"\(f(g))\" />"
        }
        if let w = fr.wrap { x += wrapXML(w.mode, w.top, w.left, w.bottom, w.right, side: w.side) } else { x += wrapXML("None") }
        return x + "</TextFrame>"
    }

    /// A linked picture file. Pictures come in cropped to fill the frame (as photos run) or fit whole (as ads do).
    private func picture(_ r: CGRect, path: String, stroke: CGFloat, fill: Bool, wrap: Wrap?, stretch: Bool = false,
                         focus: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> String {
        let strokeAttrs = stroke > 0
            ? "StrokeWeight=\"\(f(stroke))\" StrokeColor=\"Color/Black\" StrokeAlignment=\"InsideAlignment\""
            : "StrokeWeight=\"0\" StrokeColor=\"Swatch/None\""
        var x = "<Rectangle Self=\"\(id())\" ContentType=\"GraphicType\" StoryTitle=\"$ID/\" \(common) FillColor=\"Swatch/None\" \(strokeAttrs) "
            + "AppliedObjectStyle=\"ObjectStyle/$ID/[None]\" ItemTransform=\"\(at(r))\">" + rectPath(r.width, r.height)
        x += "<FrameFittingOption AutoFit=\"false\" LeftCrop=\"0\" TopCrop=\"0\" RightCrop=\"0\" BottomCrop=\"0\" FittingOnEmptyFrame=\"\(fill ? "FillProportionally" : "Proportionally")\" FittingAlignment=\"CenterAnchor\" />"
        if let w = wrap { x += wrapXML(w.mode, w.top, w.left, w.bottom, w.right, side: w.side) } else { x += wrapXML("None") }
        if let l = link(path), l.bounds.width > 0, l.bounds.height > 0 {
            let s = fill ? max(r.width / l.bounds.width, r.height / l.bounds.height) : min(r.width / l.bounds.width, r.height / l.bounds.height)
            let sx = stretch ? r.width / l.bounds.width : s, sy = stretch ? r.height / l.bounds.height : s
            // the crop Typeset shows: the hidden span slides with the focus (centred for a picture fitted whole)
            let fx = fill ? focus.x : 0.5, fy = fill ? focus.y : 0.5
            let tx = (r.width - l.bounds.width * sx) * fx, ty = (r.height - l.bounds.height * sy) * fy
            let transform = "\(f(sx)) 0 0 \(f(sy)) \(f(tx)) \(f(ty))"
            var props = "<GraphicBounds Left=\"0\" Top=\"0\" Right=\"\(f(l.bounds.width))\" Bottom=\"\(f(l.bounds.height))\" />"
            if embed, let data = l.data { props += "<Contents><![CDATA[\(data.base64EncodedString())]]></Contents>" }       // the file itself, as InDesign embeds a link
            let bounds = "<Properties>\(props)</Properties>"
            if l.isPDF {
                x += "<PDF Self=\"\(id())\" OverriddenPageItemProps=\"\" LocalDisplaySetting=\"Default\" ImageTypeName=\"$ID/Adobe PDF\" AppliedObjectStyle=\"ObjectStyle/$ID/[None]\" "
                    + "ItemTransform=\"\(transform)\" Visible=\"true\" Name=\"$ID/\">" + bounds
                    + "<PDFAttribute PageNumber=\"1\" PDFCrop=\"CropMedia\" TransparentBackground=\"true\" />"
                    + wrapXML("None") + linkXML(l) + "</PDF>"
            } else {
                let ppi = l.ppi ?? 72
                x += "<Image Self=\"\(id())\" Space=\"$ID/#Links_RGB\" ActualPpi=\"\(f(ppi)) \(f(ppi))\" EffectivePpi=\"\(f(ppi / s)) \(f(ppi / s))\" ImageRenderingIntent=\"UseColorSettings\" "
                    + "OverriddenPageItemProps=\"\" LocalDisplaySetting=\"Default\" ImageTypeName=\"$ID/\(Self.formatName(l.ext))\" "
                    + "AppliedObjectStyle=\"ObjectStyle/$ID/[None]\" ItemTransform=\"\(transform)\" Visible=\"true\" Name=\"$ID/\">" + bounds
                    + "<ClippingPathSettings ClippingType=\"None\" InvertPath=\"false\" IncludeInsideEdges=\"false\" RestrictToFrame=\"false\" UseHighResolutionImage=\"true\" Threshold=\"25\" Tolerance=\"2\" InsetFrame=\"0\" AppliedPathName=\"$ID/\" Index=\"-1\" />"
                    + "<ImageIOPreference ApplyPhotoshopClippingPath=\"true\" AllowAutoEmbedding=\"true\" AlphaChannelName=\"$ID/\" />"
                    + wrapXML("None") + linkXML(l) + "</Image>"
            }
        }
        return x + "</Rectangle>"
    }

    private static func formatName(_ ext: String) -> String {
        switch ext {
        case "pdf": "Adobe PDF"
        case "png": "Portable Network Graphics (PNG)"
        case "tif", "tiff": "TIFF"
        case "gif": "GIF"
        default: "JPEG"
        }
    }

    private func linkXML(_ l: Link) -> String {
        let format = Self.formatName(l.ext)
        // a converted picture has no file of its own outside the package, so its link names the one in Links
        let path = embed && !l.converted ? l.url.path : linksDir.appendingPathComponent(l.name).path
        let uri = "file:" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)
        let df = ISO8601DateFormatter(); df.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
        let stamp = df.string(from: Date())
        return "<Link Self=\"\(id())\" AssetURL=\"$ID/\" AssetID=\"$ID/\" LinkResourceURI=\"\(esc(uri))\" LinkResourceFormat=\"$ID/\(format)\" StoredState=\"\(embed ? "Embedded" : "Normal")\" "
            + "LinkClassID=\"35906\" LinkClientID=\"257\" LinkResourceModified=\"false\" LinkObjectModified=\"false\" ShowInUI=\"true\" CanEmbed=\"true\" CanUnembed=\"true\" CanPackage=\"true\" "
            + "ImportPolicy=\"NoAutoImport\" ExportPolicy=\"NoAutoExport\" LinkImportStamp=\"file 0 \(l.bytes)\" LinkImportModificationTime=\"\(stamp)\" LinkImportTime=\"\(stamp)\" "
            + "LinkResourceSize=\"0~\(String(l.bytes, radix: 16))\" RenditionData=\"Actual\" PDFIdentifier=\"0\" SourceObjectName=\"\" />"
    }

    /// The file behind a picture path, as InDesign will see it: its size in points and resolution.
    private func link(_ path: String) -> Link? {
        if let l = links[path] { return l }
        guard let url = IssueStore.imageURL(for: path), FileManager.default.fileExists(atPath: url.path),
              let img = NSImage(contentsOf: url) else { return nil }
        let isPDF = url.pathExtension.lowercased() == "pdf"
        var bounds = img.size
        var ppi: CGFloat?
        if !isPDF, let rep = img.representations.first, rep.pixelsWide > 0, rep.size.width > 0 {
            bounds = rep.size
            ppi = CGFloat(rep.pixelsWide) / rep.size.width * 72
        }
        var name = url.lastPathComponent
        if name.hasPrefix("seed:") { name = String(name.dropFirst(5)) }
        var n = 2
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        while linkNames.contains(name) { name = "\(base)-\(n).\(ext)"; n += 1 }
        linkNames.insert(name)
        var bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        var l = Link(name: name, url: url, bounds: bounds, ppi: ppi, bytes: bytes, isPDF: isPDF,
                     data: embed ? try? Data(contentsOf: url) : nil, ext: ext.lowercased())
        if !Self.placeable.contains(ext.lowercased()) {
            // an iPhone HEIC, a WebP, a PSD…: InDesign can't place it, so it goes as JPEG (or PNG, to keep transparency)
            guard let (data, newExt) = Self.convert(img) else { return nil }
            l.data = data; l.ext = newExt; l.converted = true
            bytes = data.count; l.bytes = bytes
            linkNames.remove(name)
            var conv = "\(base).\(newExt)"; var k = 2
            while linkNames.contains(conv) { conv = "\(base)-\(k).\(newExt)"; k += 1 }
            linkNames.insert(conv)
            l.name = conv
        }
        links[path] = l
        return l
    }

    /// A picture re-encoded for InDesign: PNG when it has transparency, JPEG otherwise.
    private static func convert(_ img: NSImage) -> (Data, String)? {
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        if rep.hasAlpha, let png = rep.representation(using: .png, properties: [:]) { return (png, "png") }
        guard let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else { return nil }
        return (jpg, "jpg")
    }

    // MARK: stories

    struct Run {
        var text: String
        var fontStyle: String?
        var tracking: CGFloat = 0           // 1/1000 em
        var scale: CGFloat = 100            // horizontal scale, per cent
        var leading: CGFloat?
        var noBreak = false
    }
    struct Para { var style: String; var attrs: [String: String] = [:]; var runs: [Run] }

    private func story(_ sid: String, _ paras: [Para]) {
        var x = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
            + "<idPkg:Story xmlns:idPkg=\"http://ns.adobe.com/AdobeInDesign/idml/1.0/packaging\" DOMVersion=\"21.5\">\n"
            + "\t<Story Self=\"\(sid)\" UserText=\"true\" IsEndnoteStory=\"false\" AppliedTOCStyle=\"n\" TrackChanges=\"false\" StoryTitle=\"$ID/\" AppliedNamedGrid=\"n\">\n"
            + "\t\t<StoryPreference OpticalMarginAlignment=\"false\" OpticalMarginSize=\"12\" FrameType=\"TextFrameType\" StoryOrientation=\"Horizontal\" StoryDirection=\"LeftToRightDirection\" />\n"
            + "\t\t<InCopyExportOption IncludeGraphicProxies=\"true\" IncludeAllResources=\"false\" />\n"
        let paras = paras.filter { !$0.runs.isEmpty }
        for (i, p) in paras.enumerated() {
            // character attributes (point size) go on every run: InDesign ignores them on the paragraph range
            let charKeys: Set<String> = ["PointSize"]
            let attrs = p.attrs.filter { !charKeys.contains($0.key) }.sorted { $0.key < $1.key }.map { " \($0.key)=\"\(esc($0.value))\"" }.joined()
            let charAttrs = p.attrs.filter { charKeys.contains($0.key) }.sorted { $0.key < $1.key }.map { " \($0.key)=\"\(esc($0.value))\"" }.joined()
            x += "\t\t<ParagraphStyleRange AppliedParagraphStyle=\"ParagraphStyle/\(esc(p.style))\"\(attrs)>\n"
            for (k, r) in p.runs.enumerated() {
                var a = charAttrs
                if let s = r.fontStyle { a += " FontStyle=\"\(s)\"" }
                if abs(r.tracking) >= 0.005 { a += " Tracking=\"\(f((r.tracking * 100).rounded() / 100))\"" }
                if abs(r.scale - 100) >= 0.005 { a += " HorizontalScale=\"\(f((r.scale * 100).rounded() / 100))\"" }
                if r.noBreak { a += " NoBreak=\"true\"" }
                x += "\t\t\t<CharacterStyleRange AppliedCharacterStyle=\"CharacterStyle/$ID/[No character style]\"\(a)>"
                if let l = r.leading { x += "<Properties><Leading type=\"unit\">\(f(l))</Leading></Properties>" }
                x += "<Content>\(esc(r.text))</Content>"
                if k == p.runs.count - 1, i < paras.count - 1 { x += "<Br />" }
                x += "</CharacterStyleRange>\n"
            }
            x += "\t\t</ParagraphStyleRange>\n"
        }
        x += "\t</Story>\n</idPkg:Story>\n"
        stories.append((sid, x))
    }

    /// A headline's runs: the plain words, and any *title* in the family's bold italic.
    private func headlineRuns(_ markup: String, size: CGFloat) -> [Run] {
        let att = Composer.headline(markup: markup, size: size)
        var runs: [Run] = []
        att.enumerateAttribute(.font, in: NSRange(location: 0, length: att.length)) { value, range, _ in
            let italic = ((value as? NSFont)?.fontName ?? "").contains("It")
            runs.append(Run(text: (att.string as NSString).substring(with: range), fontStyle: italic ? "Bold Italic" : nil, leading: size * 1.04))
        }
        return runs
    }

    private func simpleStory(_ style: String, _ text: String, attrs: [String: String] = [:], fontStyle: String? = nil, leading: CGFloat? = nil) -> String {
        let sid = id()
        story(sid, [Para(style: style, attrs: attrs, runs: [Run(text: text, fontStyle: fontStyle, leading: leading)])])
        return sid
    }

    private func em(_ points: CGFloat) -> CGFloat { points / HouseStyle.bodySize * 1000 }

    /// How far TextKit lets a hyphenated line run past its column, in points (measured: up to about 0.23).
    static let hyphenOverhang: CGFloat = 0.3

    /// The width of a space in the body face, as TextKit sets it.
    private func spaceAdvance(_ style: String?) -> CGFloat {
        let name = ["Italic": "MinionPro-It", "Bold": "MinionPro-Bold", "Bold Italic": "MinionPro-BoldIt"][style ?? ""] ?? "MinionPro-Regular"
        return (" " as NSString).size(withAttributes: [.font: HouseStyle.font(name, HouseStyle.bodySize)]).width
    }

    /// A setting's word spacing as InDesign's justification settings. Minimum, desired and maximum are all Typeset's
    /// value: Typeset's composer fills a line at that spacing and only ever stretches it to justify, so InDesign must
    /// not squeeze spaces to take another word, and with nothing "within limits" to prefer it takes the hyphenation
    /// point Typeset took rather than stretching instead.
    private func wordSpacing(_ fit: Fit) -> [String: String] {
        guard abs(fit.wordSpace) > 0.001 else { return [:] }
        let v = f(CGFloat(100 + 100 * Double(fit.wordSpace)))
        return ["MinimumWordSpacing": v, "DesiredWordSpacing": v, "MaximumWordSpacing": v]
    }

    private func fontStyle(_ font: NSFont?) -> String? {
        let n = font?.fontName ?? ""
        if n.contains("BoldIt") { return "Bold Italic" }
        if n.hasSuffix("-It") || n.contains("Italic") { return "Italic" }
        if n.contains("Bold") { return "Bold" }
        return nil
    }

    /// A story's body as one IDML story: its paragraphs with their italic and bold runs, the copyfit as overrides,
    /// and "Continued from Page N." set in italics where each later block takes it up.
    private func bodyStory(_ a: Article, blocks: [(page: Int, block: StoryBlock)]) -> String {
        let sid = id()
        let fit = composer.settings[a.id] ?? .neutral
        let att = composer.body(a)
        let ns = att.string as NSString
        var inserts: [Int: String] = [:]
        var hyphens: Set<Int> = []
        for (k, item) in blocks.enumerated() {
            guard let r = pages[item.page].blockResults[item.block.id] else { continue }
            hyphens.formUnion(r.hyphens)
            if k > 0, let from = r.continuedFrom, r.start < r.total { inserts[r.start] = "Continued from Page \(from). " }
        }
        // a discretionary hyphen (U+00AD) wherever Typeset broke a word, and automatic hyphenation off in the Body
        // style, so InDesign hyphenates exactly where Typeset did
        let leading: CGFloat? = abs(fit.leading - HouseStyle.leading) > 0.01 ? fit.leading : nil
        func digit(_ k: Int) -> Bool { k < ns.length && (0x30...0x39).contains(ns.character(at: k)) }      // an ASCII digit; safe on surrogates
        // A space as wide as Typeset sets it. TextKit scales a space's glyph but adds tracking and the word-space
        // change unscaled, where InDesign takes word spacing as a share of the space and may scale its tracking.
        // A space run at 100% with the difference as tracking comes out the same in both, whatever InDesign does
        func space(_ style: String?, glyphScale: CGFloat, trackingPts: CGFloat, wordSpacePts: CGFloat, paraWordSpace: CGFloat) -> Run {
            let sw = spaceAdvance(style)
            let t = sw * glyphScale + trackingPts + wordSpacePts - sw * (1 + paraWordSpace)
            return Run(text: " ", fontStyle: style, tracking: em(t), scale: 100, leading: leading)
        }
        var paras: [Para] = []
        for (i, r) in Composer.paragraphRanges(att.string).enumerated() where r.length > 0 {
            var cuts: Set<Int> = [r.location, NSMaxRange(r)]
            att.enumerateAttribute(.font, in: r, options: []) { _, rr, _ in cuts.insert(rr.location); cuts.insert(NSMaxRange(rr)) }
            // a run set on its own is the end of a paragraph from `from`, or all of it. A whole paragraph is set the
            // way the story's uniform level is, as overrides on the paragraph; the end of one keeps Typeset's own
            // model, each space carrying its share of the word-space change as tracking, so the lines break alike
            var paraFit = fit
            var tail = fit.local[i].flatMap { $0.from < r.length ? (start: r.location + $0.from, fit: Fit(level: $0.level)) : nil }
            if let t = tail, t.start == r.location { paraFit = t.fit; tail = nil }
            if let t = tail { cuts.insert(t.start) }
            let scaled = abs(paraFit.glyphScale - 1) > 0.0005
            for k in r.location..<NSMaxRange(r) where ns.character(at: k) == 0x20 && (scaled || tail.map { k >= $0.start } ?? false) {
                cuts.insert(k); cuts.insert(k + 1)
            }
            // Typeset's hyphenation points, each its own run: TextKit draws the hyphen scaled but untracked
            for h in hyphens where h > r.location && h < NSMaxRange(r) { cuts.insert(h) }
            // places Typeset never breaks (Unicode line breaking) and InDesign would: a hyphen before a digit ("7-3",
            // "38-14") and a space before an apostrophe that starts a word ("Li ’30"). Those characters are kept
            // together with No Break
            var together: Set<Int> = []
            for k in (r.location + 1)..<max(r.location + 1, NSMaxRange(r) - 1)
            where (ns.character(at: k) == 0x2D && digit(k + 1)) || (ns.character(at: k) == 0x20 && ns.character(at: k + 1) == 0x2019) {
                for j in (k - 1)...(k + 1) { together.insert(j); cuts.insert(j); cuts.insert(j + 1) }
            }
            for pos in inserts.keys where pos > r.location && pos < NSMaxRange(r) { cuts.insert(pos) }
            let sorted = cuts.sorted()
            // where a later block takes the story up, the paragraph is split: the part before is justified to its
            // last line (it is mid-paragraph, as Typeset sets it) and the rest starts in the next frame, indented,
            // with "Continued from Page N.", so the frame break lands where Typeset's block break did
            var attrs = wordSpacing(paraFit)
            var runs: [Run] = []
            for (lo, hi) in zip(sorted, sorted.dropFirst()) where hi > lo {
                if let lead = inserts[lo] {
                    if lo > r.location {
                        if var last = runs.popLast() {
                            while last.text.hasSuffix(" ") { last.text.removeLast() }
                            if !last.text.isEmpty { runs.append(last) }
                        }
                        var before = attrs; before["Justification"] = "FullyJustified"
                        paras.append(Para(style: "Body", attrs: before, runs: runs))
                        runs = []
                    }
                    attrs["StartParagraph"] = "NextFrame"
                    // set as Typeset sets it: the story's tracking and scale, spaces without the word-space change
                    for (k, word) in lead.components(separatedBy: " ").enumerated() {
                        if k > 0 {
                            runs.append(space("Italic", glyphScale: fit.glyphScale, trackingPts: fit.tracking, wordSpacePts: 0, paraWordSpace: paraFit.wordSpace))
                        }
                        if !word.isEmpty { runs.append(Run(text: word, fontStyle: "Italic", tracking: em(fit.tracking), scale: fit.glyphScale * 100, leading: leading)) }
                    }
                }
                let level = tail.map { lo >= $0.start ? $0.fit : paraFit } ?? paraFit
                let style = fontStyle(att.attribute(.font, at: lo, effectiveRange: nil) as? NSFont)
                if hyphens.contains(lo) {
                    // TextKit adds no tracking to the hyphen it sets, and lets a hyphenated line overhang the column
                    // by up to about a quarter point. The hyphen's run gives InDesign the same allowance as negative
                    // tracking, which only moves the empty space after a hyphen that ends a line
                    runs.append(Run(text: "\u{00AD}", fontStyle: style, tracking: em(-Self.hyphenOverhang), scale: level.glyphScale * 100, leading: leading))
                }
                let piece = ns.substring(with: NSRange(location: lo, length: hi - lo))
                if piece == " ", scaled || level != paraFit {
                    var sp = space(style, glyphScale: level.glyphScale, trackingPts: level.tracking,
                                   wordSpacePts: level.wordSpace * Composer.spaceWidth, paraWordSpace: paraFit.wordSpace)
                    sp.noBreak = together.contains(lo)
                    runs.append(sp)
                } else {
                    runs.append(Run(text: piece, fontStyle: style, tracking: em(level.tracking) / level.glyphScale, scale: level.glyphScale * 100,
                                    leading: leading, noBreak: together.contains(lo)))
                }
            }
            paras.append(Para(style: "Body", attrs: attrs, runs: runs))
        }
        story(sid, paras)
        return sid
    }

    // MARK: measuring, so the first baseline lands where Typeset's does

    private func firstBaseline(_ s: NSAttributedString, width: CGFloat, pitch: CGFloat? = nil) -> CGFloat {
        guard s.length > 0 else { return 0 }
        let storage = NSTextStorage(attributedString: s)
        let lm = NSLayoutManager()
        storage.addLayoutManager(lm)
        let tc = FlowContainer(size: CGSize(width: max(width, 10), height: 1e6))
        tc.lineFragmentPadding = 0
        tc.pitch = pitch
        lm.addTextContainer(tc)
        lm.ensureLayout(for: tc)
        guard lm.numberOfGlyphs > 0 else { return 0 }
        return lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY + lm.location(forGlyphAt: 0).y
    }

    private var bodyBaselines: [CGFloat: CGFloat] = [:]
    private func bodyBaseline(leading: CGFloat) -> CGFloat {
        if let b = bodyBaselines[leading] { return b }
        let s = NSAttributedString(string: "Xg", attributes: [.font: HouseStyle.bodyFont, .paragraphStyle: Composer.bodyStyle(leading: leading)])
        let b = firstBaseline(s, width: 300, pitch: leading)
        bodyBaselines[leading] = b
        return b
    }

    // MARK: pages

    func build() throws {
        var appearances: [Article.ID: [(page: Int, block: StoryBlock)]] = [:]
        for (i, p) in layout.pages.enumerated() {
            for b in p.readingOrder { appearances[b.article, default: []].append((i, b)) }
        }
        var frameIDs: [StoryBlock.ID: String] = [:]
        for list in appearances.values { for item in list { frameIDs[item.block.id] = id() } }
        var bodyStories: [Article.ID: String] = [:]
        for (aid, list) in appearances.sorted(by: { $0.value[0].page < $1.value[0].page || ($0.value[0].page == $1.value[0].page && $0.value[0].block.frame.y < $1.value[0].block.frame.y) }) {
            guard let a = articles[aid] else { continue }
            bodyStories[aid] = bodyStory(a, blocks: list)
        }
        let firstPage = appearances.mapValues { $0[0].page + 1 }
        var threads: [StoryBlock.ID: (prev: String, next: String)] = [:]
        for list in appearances.values {
            for (k, item) in list.enumerated() {
                threads[item.block.id] = (k > 0 ? frameIDs[list[k - 1].block.id]! : "n", k + 1 < list.count ? frameIDs[list[k + 1].block.id]! : "n")
            }
        }
        for (i, page) in layout.pages.enumerated() {
            spread(index: i, page: page, composed: pages[i], frameIDs: frameIDs, threads: threads, bodyStories: bodyStories, firstPage: firstPage)
        }
    }

    private func spread(index i: Int, page: PageLayout, composed cp: ComposedPage, frameIDs: [StoryBlock.ID: String],
                        threads: [StoryBlock.ID: (prev: String, next: String)], bodyStories: [Article.ID: String], firstPage: [Article.ID: Int]) {
        let spreadID = id(), pageID = id()
        var under: [String] = []       // fills and rules
        var text: [String] = []        // body and headline frames
        var over: [String] = []        // pictures and the small frames with wraps, above the text they push

        if page.isFront { frontMatter(page, firstPage: firstPage, under: &under, over: &over) }
        else { folio(number: i + 1, section: cp.section, under: &under, over: &over) }

        let obs = composer.obstacles(page, articles: articles)
        let aligned = composer.alignedBodyTops(page, articles: articles, obs)
        pageColumns = page.stories.flatMap { b -> [CGRect] in
            let f = b.frame.rect
            let w = (f.width - CGFloat(b.columns - 1) * HouseStyle.gutter) / CGFloat(b.columns)
            return (0..<b.columns).map { CGRect(x: f.minX + CGFloat($0) * (w + HouseStyle.gutter), y: f.minY, width: w, height: f.height) }
        }
        for b in page.readingOrder {
            guard let a = articles[b.article], let bodyID = bodyStories[a.id], let frameID = frameIDs[b.id] else { continue }
            let frame = b.frame.rect
            let fit = composer.settings[a.id] ?? .neutral
            let avoid = composer.avoid(for: b, on: page, obs)
            let g = composer.blockGeometry(a, frame: frame, columns: b.columns, headlineSize: b.headlineSize, avoid: avoid, bylineColumns: b.bylineColumns, bodyTop: aligned[b.id], draw: true)
            let r = cp.blockResults[b.id]
            // the kicker: small bold capitals over the headline, with its short rule
            if let k = g.kicker, !a.kicker.trimmed.isEmpty {
                let t = Composer.kicker(a.kicker.trimmed)
                let w = min(k.width, ceil(t.size().width) + 2)
                let sid = id()
                story(sid, [Para(style: "Folio", attrs: ["PointSize": f(HouseStyle.kickerSize)],
                                 runs: [Run(text: a.kicker.trimmed.uppercased(), tracking: 120, leading: 12)])])
                text.append(textFrame(Frame(rect: CGRect(x: k.minX, y: k.minY, width: k.width, height: 13), story: sid, firstBaseline: 9.5, ignoreWrap: true)))
                under.append(line(from: CGPoint(x: k.minX, y: k.minY + 13), to: CGPoint(x: k.minX + w, y: k.minY + 13), weight: 0.5))
            }
            let thread = threads[b.id] ?? ("n", "n")
            // the body: threaded, on its own grid at the story's leading
            let body = CGRect(x: frame.minX, y: g.bodyTop, width: frame.width, height: max(1, frame.maxY - g.bodyTop))
            text.append(textFrame(Frame(rect: body, story: bodyID, prev: thread.prev, next: thread.next, columns: b.columns,
                                        firstBaseline: bodyBaseline(leading: fit.leading), ignoreWrap: false, grid: fit.leading, id: frameID)))
            // the headline across the top of the block
            let head = a.plainHeadline.trimmed
            let headTop = g.headTop + (g.kicker?.height ?? 0)
            if !head.isEmpty, g.bodyTop - headTop > HouseStyle.headlineGap {
                let used = g.bodyTop - headTop - HouseStyle.headlineGap
                let sid = id()
                story(sid, [Para(style: "Headline", attrs: ["PointSize": f(b.headlineSize)], runs: headlineRuns(a.headline.trimmed, size: b.headlineSize))])
                let b0 = firstBaseline(Composer.headline("Xg", size: b.headlineSize), width: frame.width)
                // body text keeps 8 pt clear above a picture and 10 below; display type only 4. A picture snapped
                // to the byline rule would catch the headline's frame by that difference, so the headline only
                // minds wraps when a picture really is in its band, the test Typeset's composer makes
                let band = CGRect(x: frame.minX, y: headTop, width: frame.width, height: used)
                let inTheWay = avoid.contains {
                    CGRect(x: $0.minX, y: $0.minY + 8 - Composer.displayClearance, width: $0.width,
                           height: max(1, $0.height - (8 - Composer.displayClearance) - (10 - Composer.displayClearance))).intersects(band)
                }
                text.append(textFrame(Frame(rect: CGRect(x: frame.minX, y: headTop, width: frame.width, height: used), story: sid,
                                            firstBaseline: b0, ignoreWrap: !inTheWay)))
            }
            // the byline between its rules; the body keeps 4 pt clear below it
            if let by = g.byline {
                let name = drawnBaseline(a.author.trimmed, face: "Raleway-SemiBold", size: 12, baseline: 14.8)
                let title = drawnBaseline(a.authorTitle.trimmed, face: "MyriadPro-It", size: 10, baseline: 29.1)
                // the names as Typeset wrapped them, so InDesign breaks the same lines (at "and", not mid-name)
                let lines = Composer.bylineLines(a.author.trimmed, width: by.width)
                var paras = lines.enumerated().map { i, l in
                    Para(style: "Byline", runs: [Run(text: l, leading: i == 0 ? name : HouseStyle.bylineLeading)])
                }
                if !a.authorTitle.trimmed.isEmpty { paras.append(Para(style: "Byline Title", runs: [Run(text: a.authorTitle.trimmed, leading: title - name)])) }
                let sid = id(); story(sid, paras)
                under.append(line(from: CGPoint(x: by.minX, y: by.minY), to: CGPoint(x: by.maxX, y: by.minY), weight: 0.5))
                under.append(line(from: CGPoint(x: by.minX, y: by.maxY), to: CGPoint(x: by.maxX, y: by.maxY), weight: 0.5))
                over.append(textFrame(Frame(rect: by, story: sid, firstBaseline: name, wrap: fitted(Wrap(mode: "BoundingBoxTextWrap", bottom: 4), around: by))))
            }
            // the jump line in the last column's last slot; the body jumps over it
            if let r, r.jumped || r.online {
                let line = r.jumped ? "See \(HouseStyle.jumpWord(a.headline)), Page \(r.jumpTo ?? 0)." : HouseStyle.onlineLine
                let sid = simpleStory("Jump Line", line)
                let j = g.jump
                let jr = CGRect(x: j.minX, y: j.minY, width: j.width, height: j.height + 5)
                over.append(textFrame(Frame(rect: jr, story: sid, firstBaseline: j.height - 2, wrap: fitted(Wrap(mode: "JumpObjectTextWrap"), around: jr))))
            }
        }

        for rule in Composer.storyRules(page, results: cp.blockResults, around: obs.geoms.values.map(\.full)) {
            under.append(line(from: rule.from, to: rule.to, weight: HouseStyle.storyRule))
        }

        for inset in page.insets {
            guard let g = composer.geometry(inset, inset.article.flatMap { articles[$0] }, inset.extra.flatMap { extras[$0] }) else { continue }
            switch inset.kind {
            case .teaser:
                let path = inset.article.flatMap { articles[$0] }?.photos.first(where: { $0.id == inset.photo })?.path ?? ""
                over.append(picture(g.picture, path: path, stroke: 0, fill: true, wrap: nil, focus: inset.focus))
            case .photo:
                let path = inset.article.flatMap { articles[$0] }?.photos.first(where: { $0.id == inset.photo })?.path ?? ""
                over.append(picture(g.picture, path: path, stroke: HouseStyle.photoOutline, fill: true, wrap: fitted(pictureWrap, around: g.picture), focus: inset.focus))
                if let t = g.text, let tr = g.textRect { over.append(caption(t, in: tr)) }
            case .extra:
                guard let e = inset.extra.flatMap({ extras[$0] }) else { continue }
                over.append(picture(g.picture, path: e.path, stroke: 0, fill: false, wrap: fitted(pictureWrap, around: g.picture)))
                if let t = g.text, let tr = g.textRect { over.append(caption(t, in: tr)) }
            case .pullQuote:
                guard let t = g.text, let tr = g.textRect else { continue }
                let size: CGFloat = g.picture.width >= 300 ? 20 : 17
                let sid = simpleStory("Pull Quote", t.string, attrs: ["PointSize": f(size)], leading: size * 1.2)
                let b0 = firstBaseline(t, width: tr.width) - 2
                over.append(textFrame(Frame(rect: g.picture, story: sid, firstBaseline: b0, inset: 10, wrap: fitted(pictureWrap, around: g.picture), stroke: HouseStyle.pullQuoteRule)))
            }
        }

        let grid = layout.grid
        var positions: [String] = []
        for c in 0..<grid.columns { positions.append(f(grid.x(c) - HouseStyle.margin)); positions.append(f(grid.x(c) + grid.colWidth - HouseStyle.margin)) }
        var x = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
            + "<idPkg:Spread xmlns:idPkg=\"http://ns.adobe.com/AdobeInDesign/idml/1.0/packaging\" DOMVersion=\"21.5\">\n"
            + "\t<Spread Self=\"\(spreadID)\" PageTransitionType=\"None\" PageTransitionDirection=\"NotApplicable\" PageTransitionDuration=\"Medium\" ShowMasterItems=\"true\" "
            + "PageCount=\"1\" BindingLocation=\"0\" SpreadHidden=\"false\" AllowPageShuffle=\"true\" ItemTransform=\"1 0 0 1 0 0\" FlattenerOverride=\"Default\">\n"
            + "\t\t<Page Self=\"\(pageID)\" TabOrder=\"\" AppliedMaster=\"ud6\" OverrideList=\"\" MasterPageTransform=\"1 0 0 1 0 0\" Name=\"\(i + 1)\" "
            + "AppliedTrapPreset=\"TrapPreset/$ID/kDefaultTrapStyleName\" GeometricBounds=\"0 0 \(f(HouseStyle.page.height)) \(f(HouseStyle.page.width))\" "
            + "ItemTransform=\"1 0 0 1 \(f(-ox)) \(f(-oy))\" LayoutRule=\"UseMaster\" SnapshotBlendingMode=\"IgnoreLayoutSnapshots\" OptionalPage=\"false\" GridStartingPoint=\"TopOutside\" UseMasterGrid=\"true\">\n"
            + "\t\t\t<Properties><PageColor type=\"enumeration\">UseMasterColor</PageColor></Properties>\n"
            + "\t\t\t<MarginPreference ColumnCount=\"\(grid.columns)\" ColumnGutter=\"\(f(HouseStyle.gutter))\" Top=\"\(f(page.isFront ? HouseStyle.Front.leadTop : HouseStyle.insideTop))\" "
            + "Bottom=\"\(f(HouseStyle.page.height - HouseStyle.bottom))\" Left=\"\(f(HouseStyle.margin))\" Right=\"\(f(HouseStyle.margin))\" ColumnDirection=\"Horizontal\" ColumnsPositions=\"\(positions.joined(separator: " "))\" />\n"
            + "\t\t</Page>\n"
        for item in under + text + over { x += "\t\t" + item + "\n" }
        x += "\t</Spread>\n</idPkg:Spread>\n"
        spreads.append((spreadID, pageID, x))
    }

    private func caption(_ t: NSAttributedString, in tr: CGRect) -> String {
        let r = tr.insetBy(dx: 0, dy: -2)
        var runs: [Run] = []
        t.enumerateAttribute(.font, in: NSRange(location: 0, length: t.length), options: []) { font, range, _ in
            let name = (font as? NSFont)?.fontName ?? ""
            let style = name.contains("Bold") ? "Bold" : (name.hasSuffix("-It") ? "Italic" : "Regular")
            runs.append(Run(text: (t.string as NSString).substring(with: range), fontStyle: style))
        }
        let sid = id()
        story(sid, [Para(style: "Caption", attrs: tr.width < 300 ? ["Justification": "LeftAlign"] : [:], runs: runs)])
        return textFrame(Frame(rect: r, story: sid, firstBaseline: firstBaseline(t, width: tr.width) + 2,
                               wrap: fitted(Wrap(mode: "BoundingBoxTextWrap", top: 0, left: HouseStyle.gutter, bottom: 8, right: HouseStyle.gutter), around: r)))
    }

    /// One line of type positioned by its baseline, as `Composer.label` draws it.
    /// Where `Composer.label` really puts a line's baseline: it frames the line from the font's ascender and lets
    /// TextKit place the baseline inside, a fraction of a point off the nominal one.
    private func drawnBaseline(_ text: String, face: String, size: CGFloat, baseline: CGFloat) -> CGFloat {
        let font = HouseStyle.font(face, size)
        guard !text.isEmpty else { return baseline }
        let s = NSAttributedString(string: text, attributes: [.font: font])
        let storage = NSTextStorage(attributedString: s)
        let lm = NSLayoutManager(); storage.addLayoutManager(lm)
        let tc = NSTextContainer(size: CGSize(width: 2000, height: 100)); tc.lineFragmentPadding = 0
        lm.addTextContainer(tc); lm.ensureLayout(for: tc)
        return baseline - font.ascender + lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY + lm.location(forGlyphAt: 0).y
    }

    private func label(_ text: String, style: String, baseline nominal: CGFloat, align: Composer.Align, width: CGFloat = 400, fontStyle: String? = nil) -> String {
        let face = ["Folio": "Raleway-Bold", "Jump Line": "Raleway-Bold"][style] ?? "Raleway-SemiBold"
        let baseline = drawnBaseline(text, face: face, size: 12, baseline: nominal)
        let x: CGFloat, just: String
        switch align {
        case .left(let l): x = l; just = "LeftAlign"
        case .center(let c): x = c - width / 2; just = "CenterAlign"
        case .right(let r): x = r - width; just = "RightAlign"
        }
        let sid = simpleStory(style, text, attrs: just == "LeftAlign" ? [:] : ["Justification": just], fontStyle: fontStyle)
        return textFrame(Frame(rect: CGRect(x: x, y: baseline - 14, width: width, height: 20), story: sid, firstBaseline: 14))
    }

    private func frontMatter(_ page: PageLayout, firstPage: [Article.ID: Int], under: inout [String], over: inout [String]) {
        typealias F = HouseStyle.Front
        under.append(fillRect(F.teaserBar, color: "Color/C=15 M=100 Y=100 K=0"))
        let teased = page.teasers.prefix(F.teaserColumns.count).compactMap { articles[$0] }
        let ts = composer.teaserSetting(teased)
        for (a, col) in zip(teased, F.teaserColumns) {
            over.append(label(firstPage[a.id].map { "Page \($0)" } ?? "Inside", style: "Teaser Page", baseline: 62.8, align: .left(col.x + 4.5), width: col.width))
            let t = Composer.teaser(a.teaserHeadline, size: ts.size, lineHeight: ts.lineHeight)
            let sid = simpleStory("Teaser", a.teaserHeadline, attrs: ["PointSize": f(ts.size)], leading: ts.size * ts.lineHeight)
            over.append(textFrame(Frame(rect: CGRect(x: col.x, y: ts.top, width: col.width, height: ts.height), story: sid,
                                        firstBaseline: firstBaseline(t, width: col.width))))
        }
        if let art = Bundle.main.url(forResource: "nameplate", withExtension: "pdf") {
            under.append(picture(F.nameplate, path: art.path, stroke: 0, fill: false, wrap: nil, stretch: true))
        }
        let df = DateFormatter(); df.dateFormat = "MMMM d, yyyy"
        over.append(label("\(df.string(from: issue.date)) | Vol. \(issue.volume) Ed. \(issue.edition)", style: "Dateline", baseline: F.datelineBaseline, align: .right(F.datelineRight)))
    }

    private func folio(number: Int, section: String, under: inout [String], over: inout [String]) {
        let df = DateFormatter(); df.dateFormat = "EEEE, MMMM d, yyyy"
        under.append(line(from: CGPoint(x: 40.7, y: 53.3), to: CGPoint(x: 760.7, y: 53.3), weight: 0.5))
        over.append(label("poly.rpi.edu", style: "Folio", baseline: 48.6, align: .left(40.3), width: 300))
        over.append(label(df.string(from: issue.date), style: "Folio", baseline: 48.6, align: .center(HouseStyle.page.width / 2)))
        over.append(label(section.isEmpty ? "\(number)" : "\(section)  •  \(number)", style: "Folio", baseline: 48.6, align: .right(760.7), width: 300))
    }

    // MARK: the package

    func package() throws -> URL {
        let fm = FileManager.default
        let dir = packageURL.deletingPathExtension().appendingPathExtension("idml-package")
        try? fm.removeItem(at: dir)
        for sub in ["META-INF", "Resources", "MasterSpreads", "Spreads", "Stories", "XML"] {
            try fm.createDirectory(at: dir.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        func put(_ name: String, _ text: String) throws {
            try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try put("mimetype", try IDMLExport.template("mimetype"))
        try put("META-INF/container.xml", try IDMLExport.template("container.xml"))
        for n in ["Styles", "Graphic", "Fonts", "Preferences"] { try put("Resources/\(n).xml", try IDMLExport.template("\(n).xml")) }
        try put("MasterSpreads/MasterSpread_ud6.xml", try IDMLExport.template("MasterSpread_ud6.xml"))
        try put("XML/Tags.xml", try IDMLExport.template("Tags.xml"))
        try put("XML/BackingStory.xml", try IDMLExport.template("BackingStory.xml"))
        for s in spreads { try put("Spreads/Spread_\(s.id).xml", s.xml) }
        for s in stories { try put("Stories/Story_\(s.id).xml", s.xml) }

        var map = try IDMLExport.template("designmap.xml")
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        map = map.replacingOccurrences(of: "@@NAME@@", with: esc(packageURL.deletingPathExtension().lastPathComponent + ".indd"))
        map = map.replacingOccurrences(of: "@@STORYLIST@@", with: (stories.map(\.id) + ["ub1"]).joined(separator: " "))
        map = map.replacingOccurrences(of: "@@SPREADS@@", with: (["<idPkg:MasterSpread src=\"MasterSpreads/MasterSpread_ud6.xml\" />"]
            + spreads.map { "<idPkg:Spread src=\"Spreads/Spread_\($0.id).xml\" />" }).joined(separator: "\n\t"))
        map = map.replacingOccurrences(of: "@@SECTIONS@@", with: "<Section Self=\"\(id())\" Length=\"\(spreads.count)\" Name=\"\" ContinueNumbering=\"true\" IncludeSectionPrefix=\"false\" Marker=\"\" "
            + "PageStart=\"\(spreads.first?.pageID ?? "n")\" SectionPrefix=\"\"><Properties><PageNumberStyle type=\"enumeration\">Arabic</PageNumberStyle></Properties></Section>")
        map = map.replacingOccurrences(of: "@@STORIES@@", with: (["<idPkg:BackingStory src=\"XML/BackingStory.xml\" />"]
            + stories.map { "<idPkg:Story src=\"Stories/Story_\($0.id).xml\" />" }).joined(separator: "\n\t"))
        try put("designmap.xml", map)

        // linked pictures, beside the package where InDesign's links point
        if !embed, !links.isEmpty {
            try fm.createDirectory(at: linksDir, withIntermediateDirectories: true)
            for l in links.values {
                let dest = linksDir.appendingPathComponent(l.name)
                try? fm.removeItem(at: dest)
                if l.converted, let data = l.data { try data.write(to: dest) } else { try fm.copyItem(at: l.url, to: dest) }
            }
        }

        // zip: the mimetype first and stored, as the format requires; everything else deflated
        try? fm.removeItem(at: packageURL)
        try fm.createDirectory(at: packageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        func zip(_ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            p.currentDirectoryURL = dir
            p.arguments = args
            let err = Pipe(); p.standardError = err; p.standardOutput = Pipe()
            try p.run(); p.waitUntilExit()
            if p.terminationStatus != 0 {
                throw IDMLExport.Failure.zip(String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "status \(p.terminationStatus)")
            }
        }
        try zip(["-X", "-0", "-q", packageURL.path, "mimetype"])
        try zip(["-X", "-r", "-q", "-D", packageURL.path, "META-INF", "designmap.xml", "Resources", "MasterSpreads", "Spreads", "Stories", "XML"])
        try? fm.removeItem(at: dir)
        return packageURL
    }
}
