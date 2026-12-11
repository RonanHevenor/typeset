import AppKit

/// Reading a story from the website, checked offline: a made-up article as the site's API gives it and a made-up
/// page, with every kind of thing a story's body holds. (GALLEY_WEB=1 in SelfTest.swift reads a real one.)
extension SelfTest {
    @MainActor
    static func webChecks(data: URL, _ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report(name, ok, detail) }
        // links
        let links: [(String, String?)] = [
            ("https://poly.rpi.edu/news/2026/10/senate-passes-budget", "senate-passes-budget"),
            ("http://poly.rpi.edu/sports/2026/01/a-win/", "a-win"),
            ("  https://poly.rpi.edu/features/2026/10/the-fair?utm_source=x#photos \n", "the-fair"),
            ("poly.rpi.edu/opinion/2026/10/a-letter", "a-letter"),
            ("https://www.poly.rpi.edu/news/2026/10/senate-passes-budget", "senate-passes-budget"),
            ("https://poly.rpi.edu/staff/ava-brook", nil),
            ("https://poly.rpi.edu/news", nil),
            ("https://poly.rpi.edu/", nil),
            ("https://poly.rpi.edu/live/2026/10/the-game", nil),
            ("https://poly.rpi.edu/news/2026/10/senate-passes-budget/extra", nil),
            ("https://example.com/news/2026/10/senate-passes-budget", nil),
            ("https://notpoly.rpi.edu.example.com/news/2026/10/x", nil),
            ("Senate passes budget", nil), ("", nil),
        ]
        let wrong = links.filter { PolyWeb.slug(in: $0.0) != $0.1 }.map(\.0)
        check("a story link is told from the site's other pages", wrong.isEmpty, wrong.joined(separator: " | "))

        let late = PolyWeb.pageURL(section: "news", published: "2026-02-01T03:54:23.024Z", slug: "s").path
        let plain = PolyWeb.pageURL(section: "news", published: "2014-10-31T23:59:59Z", slug: "s").path
        check("a story's page is filed under its month in UTC", late == "/news/2026/02/s" && plain == "/news/2014/10/s", late + " " + plain)

        let spaced = PolyWeb.mediaURL("/api/media/file/Copy of Lead #1 50%.jpg")?.absoluteString ?? "nil"
        let archived = PolyWeb.mediaURL("/archive/uploads/2019/03/a%20b.jpg")?.absoluteString ?? "nil"
        check("a picture's address holds its file name whatever is in it",
              spaced == "https://poly.rpi.edu/api/media/file/Copy%20of%20Lead%20%231%2050%25.jpg"
                && archived == "https://poly.rpi.edu/archive/uploads/2019/03/a%20b.jpg", spaced + " " + archived)

        let tidy = PolyWeb.tidy("caf&eacute; &#146;til&shy; noon<p>\u{200B}\u{00A0}R&amp;D &#x2014; 5 &lt; 6 &bogus; AT&T")
        check("entities and tags left in the site's text are undone", tidy == "café \u{2019}til noon R&D — 5 < 6 &bogus; AT&T", tidy)

        // the article
        guard let doc = (try? JSONSerialization.jsonObject(with: Data(article.utf8))) as? [String: Any] else {
            check("the web fixture is read", false, "bad JSON"); return
        }
        let s = PolyWeb.story(from: doc, page: page)
        let body = [
            "The fair opened on *Friday* with **record** crowds, the organizers said.",
            "“It rained,” said Ava. N\\*SYNC played — loudly.",
            "A second line",
            "and a third.",
            "A paragraph inside a paragraph.",
            "After the picture.",
            "**What comes next**",
            "1. First place",
            "• a note under it",
            "2. Second place",
            "A quoted paragraph.",
            "Cell one", "Cell two",
            "Words inside a block nobody has met.",
            "The end.",
        ]
        check("every paragraph of the story comes through, in order", s.body == body,
              s.body.enumerated().filter { $0.offset >= body.count || body[$0.offset] != $0.element }.map { "\($0.offset): \($0.element)" }.joined(separator: " | ") + " (\(s.body.count) of \(body.count))")
        check("the headline keeps its italics", s.headline == "The *Fair* returns" && s.kicker == "Campus Life" && s.desk == .features, s.headline)
        check("the byline has every author and their titles",
              s.author == "Ava Brook and Jo Hale, Class of 2020" && s.authorTitle == "Senior Reporter", s.author + " — " + s.authorTitle)
        let photos = s.photos.map { "\($0.media ?? 0) \($0.filename) | \($0.caption) | \($0.credit)" }
        let wanted = [
            "10 Lead Photo #1.jpg | The midway at dusk. | Ava Brook/The Polytechnic",
            "11 inline.png | A ride. | Courtesy of the Fair",
            "12 gallery one.jpg | The whole gallery. | Lee Park, Ava Brook/The Polytechnic",
            "13 gallery-two.jpg | Its own caption. | Sam Rivera/The Polytechnic",
            "14 carousel.jpg |  | Sam Rivera/The Polytechnic",
            "15 odd.jpg |  | Ava Brook/The Polytechnic",
        ]
        check("every picture comes once, with the caption and credit set under it", photos == wanted, photos.joined(separator: " ; "))
        check("what can't come with a story is said",
              s.leftOut == ["1 graph", "a file that isn't a picture (minutes.pdf)", "a part Typeset doesn't know (mystery)"], s.leftOut.joined(separator: "; "))

        // without its page the story still comes, and says what it's short of
        let bare = PolyWeb.story(from: doc, page: "")
        check("a story whose page can't be read says what it's missing",
              bare.author == "Jo Hale, Class of 2020" && bare.body == body && bare.photos.count == 6
                && bare.photos[1].credit == "Courtesy of the Fair" && bare.photos[0].credit.isEmpty
                && bare.leftOut.contains("the byline") && bare.leftOut.contains("the credit for 5 photos"),
              bare.author + " | " + bare.leftOut.joined(separator: "; "))

        // pictures
        let fm = FileManager.default
        let dir = data.appendingPathComponent("WebTest", isDirectory: true)
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        let png = rep?.representation(using: .png, properties: [:]) ?? Data()
        check("a picture is told from a page of text", PolyWeb.imageType(png) == "public.png" && PolyWeb.imageType(Data("<html>Not found</html>".utf8)) == nil)

        func web(_ name: String) -> PolyWeb.WebPhoto {
            PolyWeb.WebPhoto(url: dir.appendingPathComponent("nowhere-" + name), filename: name, caption: "New caption", credit: "")
        }
        let kept = Photo(path: dir.appendingPathComponent("1A2B3C4D-photo.jpg").path, caption: "Old", credit: "Ava Brook/The Polytechnic")
        let other = Photo(path: dir.appendingPathComponent("1A2B3C4D-team-photo.jpg").path)
        try? png.write(to: URL(fileURLWithPath: kept.path))
        try? png.write(to: URL(fileURLWithPath: other.path))
        check("a stored photo is matched to the site's by its whole file name",
              PolyWeb.matches(kept, web("photo.jpg")) && !PolyWeb.matches(other, web("photo.jpg")) && PolyWeb.matches(other, web("team-photo.jpg"))
                && PolyWeb.matches(Photo(path: "/x/photo.jpg"), web("photo.jpg")) && PolyWeb.localName(web("a/b:c.jpg")) == "a-b-c.jpg")

        var got: (photos: [Photo], missed: [PolyWeb.Missed]) = ([], [])
        var finished = false
        let asked = [web("photo.jpg"), web("photo.jpg"), web("gone.jpg")]
        Task { @MainActor in
            got = await PolyWeb.pictures(asked, into: dir, keeping: [other, kept])
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let line = PolyWeb.report(got.missed, of: 3) ?? ""
        check("a photo that can't be downloaded is reported, and a kept one is used once",
              got.photos.map(\.id) == [kept.id] && got.photos.first?.caption == "New caption" && got.photos.first?.credit == "Ava Brook/The Polytechnic"
                && got.missed.map(\.photo.filename) == ["photo.jpg", "gone.jpg"]
                && line == "2 of the story's 3 photos couldn't be downloaded (photo.jpg, gone.jpg).",
              "\(got.photos.count) kept, \(got.missed.count) missed: \(line)")
        try? fm.removeItem(at: dir)
    }

    private static func text(_ s: String, _ format: Int = 0) -> String {
        #"{"type":"text","text":"\#(s)","format":\#(format),"version":1}"#
    }

    private static func media(_ id: Int, _ file: String, photographer: String = "null", writeIn: String = "null", mime: String = "image/jpeg") -> String {
        #"{"id":\#(id),"url":"/api/media/file/\#(file)","filename":"\#(file)","mimeType":"\#(mime)","photographer":\#(photographer),"writeInPhotographer":\#(writeIn),"width":40,"height":30}"#
    }

    /// An article as /api/articles gives it at depth 2: staff are numbers, pictures are whole.
    private static var article: String {
        let p = { (kids: String) in #"{"type":"paragraph","children":[\#(kids)]}"# }
        let children = [
            p(text("The fair opened on ") + "," + text("Friday", 2) + "," + text(" with ") + ","
                + #"{"type":"link","fields":{"url":"https://example.com"},"children":[\#(text("record", 1))]}"# + ","
                + text(" crowds,\\nthe&nbsp;organizers   said.")),
            p(text("\\\"It rained,\\\" said Ava. N*SYNC played -- loud&shy;ly.") + #",{"type":"linebreak"},"#
                + text("A second line") + #",{"type":"linebreak"},{"type":"tab"},"# + text("and a third.")),
            p(#"{"type":"paragraph","children":[\#(text("A paragraph inside a paragraph.")),{"type":"upload","relationTo":"media","value":\#(media(11, "inline.png", writeIn: "\"Courtesy of the Fair\"", mime: "image/png")),"fields":{"caption":"A ride."}}]}"#
                + "," + text("After the picture.")),
            #"{"type":"heading","tag":"h3","children":[\#(text("What comes next"))]}"#,
            #"{"type":"list","listType":"number","tag":"ol","children":[{"type":"listitem","value":1,"children":[\#(text("First place"))]},"#
                + #"{"type":"listitem","value":2,"children":[{"type":"list","listType":"bullet","tag":"ul","children":[{"type":"listitem","value":1,"children":[\#(text("a note under it"))]}]}]},"#
                + #"{"type":"listitem","value":2,"children":[\#(text("Second place"))]}]}"#,
            #"{"type":"quote","children":[\#(p(text("A quoted paragraph.")))]}"#,
            #"{"type":"horizontalrule"}"#,
            #"{"type":"block","fields":{"blockType":"photo_gallery","caption":"The whole gallery.","images":["#
                + #"{"image":\#(media(12, "gallery one.jpg", photographer: "8")),"caption":"","credit":[9,7]},"#
                + #"{"image":\#(media(13, "gallery-two.jpg", photographer: "8")),"caption":"Its own caption."},"#
                + #"{"image":\#(media(10, "Lead Photo #1.jpg", photographer: "7")),"caption":"Again."}]}}"#,
            #"{"type":"block","fields":{"blockType":"carousel","images":[{"image":\#(media(14, "carousel.jpg", photographer: "8"))}]}}"#,
            #"{"type":"block","fields":{"blockType":"graph","graph":"attendance"}}"#,
            #"{"type":"table","children":[{"type":"tablerow","children":[{"type":"tablecell","children":[\#(p(text("Cell one")))]},{"type":"tablecell","children":[\#(p(text("Cell two")))]}]}]}"#,
            #"{"type":"block","fields":{"blockType":"aside","picture":\#(media(15, "odd.jpg", photographer: "7")),"words":{"root":{"type":"root","children":[\#(p(text("Words inside a block nobody has met.")))]}}}}"#,
            #"{"type":"block","fields":{"blockType":"mystery","number":4}}"#,
            #"{"type":"upload","relationTo":"media","value":\#(media(16, "minutes.pdf", mime: "application/pdf")),"fields":{}}"#,
            #"{"type":"upload","relationTo":"media","value":404,"fields":{}}"#,
            p(text("The end.")),
        ]
        return #"""
        {"id":1,"section":"features","kicker":"Campus Life","slug":"the-fair-returns","plainTitle":"The Fair returns",
         "title":{"root":{"type":"root","children":[{"type":"paragraph","children":[\#(text("The ")),\#(text("Fair", 2)),\#(text(" returns", 1))]}]}},
         "authors":[7],"writeInAuthors":[{"name":"Jo Hale, Class of 2020"}],"publishedDate":"2026-10-01T02:00:00.000Z",
         "featuredImage":\#(media(10, "Lead Photo #1.jpg", photographer: "7")),"imageCaption":"The midway at dusk.",
         "content":{"root":{"type":"root","children":[\#(children.joined(separator: ","))]}}}
        """#
    }

    /// The story's page, the parts that are read: the article data, the byline, and the credit under each picture
    /// (the gallery in another order than the article's, and the whole body printed twice, as a photo feature is).
    private static var page: String {
        func img(_ file: String) -> String {
            let inner = "/api/media/file/" + file
            let q = inner.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? inner
            return #"<img alt="" srcSet="/_next/image?url=\#(q)&amp;w=640&amp;q=90 640w" src="/_next/image?url=\#(q)&amp;w=3840&amp;q=90"/>"#
        }
        func link(_ slug: String, _ first: String, _ last: String, tail: String = "") -> String {
            #"<a class="hover:opacity-80 transition-opacity" href="/staff/\#(slug)">\#(first)<!-- --> <!-- -->\#(last)\#(tail)</a>"#
        }
        let body = #"<div class="max-w-[680px] mx-auto article-body"><p>The fair opened…</p>"#
            + #"<div id="media-11"><div>\#(img("inline.png"))</div><p class="font-meta italic">A ride.<span class="opacity-60"> Courtesy of the Fair</span></p></div>"#
            + #"<div class="my-10"><div class="grid">"#
            + #"<figure>\#(img("gallery-two.jpg"))<figcaption>Its own caption.<span class="opacity-80"> \#(link("sam-rivera", "Sam", "Rivera"))/The Polytechnic</span></figcaption></figure>"#
            + #"<figure>\#(img("Lead Photo #1.jpg"))<figcaption><span class="opacity-80">\#(link("ava-brook", "Ava", "Brook"))/The Polytechnic</span></figcaption></figure>"#
            + #"<figure>\#(img("gallery one.jpg"))<figcaption><span class="opacity-80">\#(link("lee-park", "Lee", "Park")), \#(link("ava-brook", "Ava", "Brook"))/The Polytechnic</span></figcaption></figure>"#
            + #"</div></div>"#
            + #"<figure>\#(img("carousel.jpg"))<figcaption><span class="opacity-60">\#(link("sam-rivera", "Sam", "Rivera"))/The Polytechnic</span></figcaption></figure></div>"#
        return #"""
        <html><head><script type="application/ld+json">{"@type":"BreadcrumbList"}</script>
        <script type="application/ld+json">{"@context":"https://schema.org","@type":"NewsArticle","headline":"The Fair returns","author":[{"@type":"Person","name":"Ava Brook","url":"/staff/ava-brook"},{"@type":"Person","name":"Jo Hale, Class of 2020"}]}</script></head><body>
        <article><div id="media-10">\#(img("Lead Photo #1.jpg"))</div><p data-ie-field="imageCaption" class="mt-2 italic">The midway at dusk.<span class="opacity-60"> \#(link("ava-brook", "Ava", "Brook", tail: "<!-- -->/The Polytechnic"))</span></p>
        <div class="border-b"><a href="/staff/ava-brook"><img alt="Ava Brook" src="/_next/image?url=%2Fapi%2Fmedia%2Ffile%2Fava.jpg&amp;w=96&amp;q=90"/></a>
        <div class="md:hidden"><div>By <a class="underline" href="/staff/ava-brook">Ava Brook</a> and <span>Jo Hale, Class of 2020</span></div></div>
        <div class="hidden md:block"><div><div class="font-meta"><a class="hover:text-accent/70" href="/staff/ava-brook">Ava Brook</a></div><p class="font-meta italic text-text-main mt-0.5">Senior Reporter</p></div><div><div class="font-meta">Jo Hale, Class of 2020</div></div></div></div>
        \#(body)</article><article>\#(body)</article></body></html>
        """#
    }
}
