import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Reads stories from poly.rpi.edu. The site's article API gives the copy, the section and the pictures with their
/// captions; the story's page gives what the API keeps private: the staff names in the byline and the photo credits,
/// and the byline titles.
enum PolyWeb {
    static let site = URL(string: "https://poly.rpi.edu")!
    /// Reading from the website is The Polytechnic's alone (its site's API): offered when setup names that site, and
    /// until setup names any site at all (a fresh copy of the app, before Set Up Typeset has been filled in).
    static var enabled: Bool { let h = Paper.host.lowercased(); return h.isEmpty || h == "poly.rpi.edu" || h.hasSuffix(".poly.rpi.edu") }

    enum Failure: LocalizedError {
        case notThePoly, notFound(String), unreadable(String)
        var errorDescription: String? {
            switch self {
            case .notThePoly: "That isn't a link to a story on poly.rpi.edu."
            case .notFound(let what): "\(what) isn't on poly.rpi.edu."
            case .unreadable(let what): "poly.rpi.edu sent something Typeset couldn't read for \(what)."
            }
        }
    }

    /// A picture on the website, not downloaded yet.
    struct WebPhoto: Sendable {
        var url: URL
        var filename: String
        var caption: String
        var credit: String
        /// The picture's number in the site's media library.
        var media: Int? = nil
        /// The staff the site credits (their numbers; the API keeps their names private) and the name typed in instead.
        var staff: [Int] = []
        var writeIn = ""
        /// In Newsroom: the picture's own id there and its checksum.
        var file: String? = nil
        var sha: String? = nil
    }

    /// One story as the website has it.
    struct Story: Sendable {
        /// Its page there; nil for a story in Newsroom that isn't published.
        var page: URL?
        var desk: Desk
        var headline: String
        var kicker: String
        var author: String
        var authorTitle: String
        var body: [String]
        var photos: [WebPhoto]
        /// What the story has on the website that didn't come with it ("1 graph", "the credit for 2 photos").
        var leftOut: [String] = []
        /// The story in Newsroom this was read from, when it was.
        var origin: Newsroom.Origin? = nil
    }

    /// A picture that couldn't be downloaded, and why.
    struct Missed: Sendable {
        var photo: WebPhoto
        var why: String
    }

    static let sections = ["news", "sports", "features", "opinion"]

    /// The slug in a story link: https://poly.rpi.edu/news/2026/10/<slug>. Other pages of the site (a section,
    /// a staff page) aren't stories.
    static func slug(in link: String) -> String? {
        var text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let u = URLComponents(string: text), let scheme = u.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = u.host?.lowercased(), host == "poly.rpi.edu" || host.hasSuffix(".poly.rpi.edu") else { return nil }
        let parts = u.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 4, sections.contains(parts[0].lowercased()),
              parts[1].range(of: #"^\d{4}$"#, options: .regularExpression) != nil,
              parts[2].range(of: #"^\d{2}$"#, options: .regularExpression) != nil else { return nil }
        return parts[3]
    }

    /// The slug of the story on the website with this headline, if there is exactly one that fits.
    static func slug(forHeadline headline: String) async throws -> String? {
        let wanted = normalized(headline)
        guard !wanted.isEmpty else { return nil }
        let plain = Markup.plain(headline).trimmingCharacters(in: .whitespaces)
        // the site may hold the headline with other quote marks or dashes than the issue does, so after the headline
        // as it stands, look for its plain words (every one of them has to be in the site's)
        let words = plain.split(whereSeparator: \.isWhitespace).map(String.init)
            .filter { $0.count > 1 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }
        var queries = [("equals", plain)]
        if !words.isEmpty { queries.append(("like", words.joined(separator: " "))) }
        for (op, value) in queries {
            let docs = try await articles(where: "plainTitle", op, value, limit: 25, only: ["slug", "plainTitle"])
            let exact = docs.filter { normalized(tidy($0["plainTitle"] as? String ?? "")) == wanted }
            // two stories under one headline ("Rensselaer in Brief"): no telling which is meant, so neither
            if exact.count > 1 { return nil }
            if let one = exact.first { return one["slug"] as? String }
            if op == "like", docs.count == 1 { return docs[0]["slug"] as? String }
        }
        return nil
    }

    /// The story with this slug, read from the API and its page. When the page can't be read (or `page` is false,
    /// which the headless check uses), the staff in the byline and the credits are named from their staff pages
    /// instead, and the story says what it's still short of.
    static func story(slug: String, page: Bool = true) async throws -> Story {
        var found = try await articles(where: "slug", "equals", slug, limit: 1, depth: 2).first
        if found == nil {            // a story the site renamed still answers to its old link
            found = try await articles(where: "previousSlug", "equals", slug, limit: 1, depth: 2).first
        }
        guard let doc = found else { throw Failure.notFound("That story") }
        var draft = read(doc)
        // the page: staff names for the byline and the credits, and the byline titles
        let html = page ? ((try? await text(draft.story.page!)) ?? "") : ""
        fill(&draft, from: html)
        // a name the page didn't give is asked of that person's staff page
        var names: [Int: String] = [:]
        for id in draft.unnamed where names[id] == nil {
            if let n = try? await staffName(id) { names[id] = n }
        }
        return finished(draft, names: names)
    }

    /// The story in an article as the API gives it and its page's HTML, without asking the website anything else.
    static func story(from doc: [String: Any], page html: String) -> Story {
        var draft = read(doc)
        fill(&draft, from: html)
        return finished(draft, names: [:])
    }

    // MARK: pictures

    /// Downloads the pictures into the media folder; one already there (same file from the site) is reused.
    /// A picture that didn't arrive whole, or isn't a picture, is in `missed`, never dropped quietly.
    static func pictures(_ photos: [WebPhoto], into dir: URL, keeping existing: [Photo]) async -> (photos: [Photo], missed: [Missed]) {
        var out: [Photo] = [], missed: [Missed] = [], used = Set<Photo.ID>()
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for w in photos {
            if var p = existing.first(where: { !used.contains($0.id) && matches($0, w) && fm.fileExists(atPath: $0.path) }) {
                used.insert(p.id)
                p.caption = w.caption.isEmpty ? p.caption : w.caption
                p.credit = w.credit.isEmpty ? p.credit : w.credit
                out.append(p); continue
            }
            do {
                let data = w.file == nil ? try await fetch(w.url).0 : try await Newsroom.data(w.url)
                guard let kind = imageType(data) else { throw Failure.unreadable(w.filename) }
                var name = localName(w)
                if !namesPicture(name), let ext = UTType(kind)?.preferredFilenameExtension { name += "." + ext }
                // one from Newsroom is named for what's in it, as Typeset in the browser names it
                let dest = dir.appendingPathComponent((w.sha?.prefix(8) ?? UUID().uuidString.prefix(8)) + "-" + name)
                try data.write(to: dest, options: .atomic)
                out.append(Photo(path: dest.path, caption: w.caption, credit: w.credit))
            } catch {
                missed.append(Missed(photo: w, why: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        }
        return (out, missed)
    }

    /// The pictures that could be downloaded (see `pictures`, which also says which couldn't).
    static func download(_ photos: [WebPhoto], into dir: URL, keeping existing: [Photo]) async -> [Photo] {
        await pictures(photos, into: dir, keeping: existing).photos
    }

    /// "2 of the story's 5 photos couldn't be downloaded (a.jpg, b.jpg)." for an alert; nil when none were missed.
    static func report(_ missed: [Missed], of total: Int) -> String? {
        guard !missed.isEmpty else { return nil }
        let names = missed.map(\.photo.filename).joined(separator: ", ")
        if total == 1 { return "The story's photo couldn't be downloaded (\(names))." }
        return "\(missed.count) of the story's \(total) photos couldn't be downloaded (\(names))."
    }

    /// Everything a story arrived without, as sentences for an alert: the photos that couldn't be downloaded and
    /// what the website has that Typeset can't bring ("Not brought in from the website: 1 graph."). Nil when whole.
    static func shortfall(_ story: Story, missed: [Missed]) -> String? {
        var lines = [report(missed, of: story.photos.count)].compactMap { $0 }
        if !story.leftOut.isEmpty { lines.append("Not brought in: " + story.leftOut.joined(separator: ", ") + ".") }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// A stored photo is the website's picture when it was downloaded from the same file: the site's file name,
    /// alone or after the eight characters a download puts in front.
    static func matches(_ p: Photo, _ w: WebPhoto) -> Bool {
        let stored = URL(fileURLWithPath: p.path).lastPathComponent
        let name = localName(w)
        if let sha = w.sha {
            // the same picture from Newsroom, or as it was sent to the website from there ("lead-FILE.jpg")
            return stored == sha.prefix(8) + "-" + name || w.file.map { stored.contains("-\($0).") } == true
        }
        func same(_ a: String) -> Bool {
            a == name || (!namesPicture(name) && (a as NSString).deletingPathExtension == name)
        }
        if same(stored) { return true }
        let chars = Array(stored)
        guard chars.count > 9, chars[8] == "-", chars[..<8].allSatisfy(\.isHexDigit) else { return false }
        return same(String(chars[9...]))
    }

    /// The site's file name as a file name here: no slashes or colons, and not too long for the disk.
    static func localName(_ w: WebPhoto) -> String {
        var name = String(w.filename.map { "/:\\".contains($0) || $0.isNewline || $0 == "\0" ? "-" : $0 })
            .trimmingCharacters(in: .whitespaces)
        if name.isEmpty || name == "." || name == ".." { name = "photo" }
        if name.utf8.count > 180 {
            let ext = (name as NSString).pathExtension
            var stem = (name as NSString).deletingPathExtension
            while stem.utf8.count > 170 { stem.removeLast() }
            name = ext.isEmpty ? stem : stem + "." + ext
        }
        return name
    }

    /// Whether a file name ends the way a picture's does (.jpg, .png); one that doesn't is given its ending when saved.
    private static func namesPicture(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension
        return !ext.isEmpty && UTType(filenameExtension: ext)?.conforms(to: .image) == true
    }

    /// The kind of picture these bytes are ("public.jpeg"), nil when they aren't one that can be opened.
    static func imageType(_ data: Data) -> String? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0,
              let kind = CGImageSourceGetType(src) as String?,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { return nil }
        return kind
    }

    // MARK: the API

    private static func articles(where field: String, _ op: String, _ value: String, limit: Int, depth: Int = 0,
                                 only: [String] = []) async throws -> [[String: Any]] {
        var c = URLComponents(url: site.appendingPathComponent("api/articles"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "where[\(field)][\(op)]", value: value),
                        URLQueryItem(name: "limit", value: String(limit)),
                        URLQueryItem(name: "depth", value: String(depth)),
                        URLQueryItem(name: "sort", value: "-publishedDate")]
            + only.map { URLQueryItem(name: "select[\($0)]", value: "true") }
        // a "+" in a query stands for a space to the site, so one in a headline has to be spelled out
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = c.url else { throw Failure.unreadable(value) }
        let data: Data
        do { data = try await fetch(url).0 } catch let f as Failure {
            if case .notFound = f { throw Failure.unreadable(value) }
            throw f
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let docs = json["docs"] as? [[String: Any]] else { throw Failure.unreadable(value) }
        return docs
    }

    /// Every story the website published since `date`, newest first, as the few fields a search needs: slug,
    /// section, date, headline, kicker and the copy as plain text. A hundred to a request.
    static func published(since date: Date) async throws -> [[String: Any]] {
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [[String: Any]] = []
        var page = 1
        while page <= 50 {
            var c = URLComponents(url: site.appendingPathComponent("api/articles"), resolvingAgainstBaseURL: false)!
            c.queryItems = [URLQueryItem(name: "where[publishedDate][greater_than]", value: iso.string(from: date)),
                            URLQueryItem(name: "limit", value: "100"), URLQueryItem(name: "page", value: String(page)),
                            URLQueryItem(name: "depth", value: "0"), URLQueryItem(name: "sort", value: "-publishedDate")]
                + ["slug", "section", "publishedDate", "plainTitle", "kicker", "plainContent"].map { URLQueryItem(name: "select[\($0)]", value: "true") }
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let url = c.url else { throw Failure.unreadable("the list of stories") }
            let data = try await fetch(url).0
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let docs = json["docs"] as? [[String: Any]] else { throw Failure.unreadable("the list of stories") }
            out += docs
            guard json["hasNextPage"] as? Bool == true else { break }
            page += 1
        }
        return out
    }

    private static func request(_ url: URL) -> URLRequest {
        // always the site's own answer: an Update has to see what's there now, not a copy kept from the last one
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        r.setValue("Typeset (The Polytechnic layout)", forHTTPHeaderField: "User-Agent")
        return r
    }

    /// What's at a URL. A dropped connection or a busy server is tried again, twice, a little later each time;
    /// an answer that isn't the thing itself (404, an empty reply) is an error, never empty data.
    private static func fetch(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        var last: Error = Failure.unreadable(url.lastPathComponent)
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 800_000_000) }
            do {
                let (data, response) = try await URLSession.shared.data(for: request(url))
                guard let http = response as? HTTPURLResponse else { throw Failure.unreadable(url.lastPathComponent) }
                // a file cut short on the way (fewer bytes than the site said it was sending) is asked for again
                let whole = http.expectedContentLength <= 0 || http.value(forHTTPHeaderField: "Content-Encoding") != nil
                    || Int64(data.count) == http.expectedContentLength
                switch http.statusCode {
                case 200 where !data.isEmpty && whole: return (data, http)
                case 404, 410: throw Failure.notFound(url.path)
                case 200, 408, 425, 429, 500...599: last = Failure.unreadable(url.lastPathComponent)
                default: throw Failure.unreadable(url.lastPathComponent)
                }
            } catch let f as Failure {
                throw f
            } catch {
                last = error
            }
        }
        throw last
    }

    private static func text(_ url: URL) async throws -> String {
        String(decoding: try await fetch(url).0, as: UTF8.self)
    }

    /// /<section>/<yyyy>/<mm>/<slug>, dated the way the site files it: the month it was published in, in UTC
    /// (a story put up at 9 p.m. in Troy on the 31st is under the next month), or made in when it has no such date.
    static func pageURL(section: String, published: String?, slug: String) -> URL {
        let stamp = published ?? ""
        var year = 0, month = 0
        let iso = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]] where year == 0 {
            iso.formatOptions = options
            guard let date = iso.date(from: stamp) else { continue }
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
            let d = cal.dateComponents([.year, .month], from: date)
            year = d.year ?? 0; month = d.month ?? 0
        }
        if year == 0, stamp.range(of: #"^\d{4}-\d{2}-"#, options: .regularExpression) != nil {
            year = Int(stamp.prefix(4)) ?? 0; month = Int(stamp.dropFirst(5).prefix(2)) ?? 0
        }
        return site.appendingPathComponent(String(format: "%@/%04d/%02d/%@", section, year, month, slug))
    }

    /// A picture's address. The API gives a file's name as it is ("Copy of DSC_1.jpg", "50% #2.jpg"), which a URL
    /// can't hold as written.
    static func mediaURL(_ given: String) -> URL? {
        let s = given.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "%;")
        func escaped(_ path: String, raw: Bool) -> String {
            // a file under the API's media folder is named raw; other addresses may come escaped already
            let p = raw ? path : (path.removingPercentEncoding ?? path)
            return p.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
        }
        if s.hasPrefix("/") {
            let base = site.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return URL(string: base + escaped(s, raw: s.hasPrefix("/api/media/file/")))
        }
        // anything else has to be a whole address (the old site's imports left a few that are only a word)
        guard s.lowercased().hasPrefix("http://") || s.lowercased().hasPrefix("https://"), let scheme = s.range(of: "://"),
              let slash = s[scheme.upperBound...].firstIndex(of: "/") else { return nil }
        return URL(string: s[..<slash] + escaped(String(s[slash...]), raw: false)) ?? URL(string: s)
    }

    // MARK: the article

    /// A story half read: the article's own fields are in, the names the page gives aren't yet.
    private struct Draft {
        var story: Story
        var staffAuthors: [Int] = []
        var writeIns: [String] = []
        var authors: [String] = []                 // the byline's names, once known
        var titles: [String] = []
        var names: [Int: String] = [:]             // staff the page named (a photographer's credit line)
        var graphs = 0, files: [String] = [], blocks: [String] = []
        /// Staff whose names are still wanted.
        var unnamed: [Int] {
            var ids = authors.isEmpty ? staffAuthors : []
            for p in story.photos where p.credit.isEmpty { ids += p.staff }
            return ids.reduce(into: [Int]()) { if names[$1] == nil && !$0.contains($1) { $0.append($1) } }
        }
    }

    private static func read(_ doc: [String: Any]) -> Draft {
        let section = doc["section"] as? String ?? ""
        let kicker = tidy(doc["kicker"] as? String ?? "")
        let desk: Desk = switch section {
        case "news": .news
        case "sports": .sports
        case "features": .features
        case "opinion": .opinion
        default: SmartPaste.desk(for: section + " " + kicker) ?? .news
        }
        var reader = Reader()
        reader.add(doc["featuredImage"], caption: doc["imageCaption"] as? String, credit: nil)
        reader.node(((doc["content"] as? [String: Any])?["root"] as? [String: Any]) ?? [:])
        reader.flush()

        let slug = doc["slug"] as? String ?? ""
        let page = pageURL(section: section, published: (doc["publishedDate"] as? String) ?? (doc["createdAt"] as? String), slug: slug)
        let story = Story(page: page, desk: desk, headline: headline(doc), kicker: SmartPaste.kicker(from: kicker),
                          author: "", authorTitle: "", body: reader.body, photos: reader.photos)
        var draft = Draft(story: story)
        draft.staffAuthors = ids(doc["authors"])
        draft.writeIns = (doc["writeInAuthors"] as? [Any] ?? [])
            .compactMap { ($0 as? [String: Any])?["name"] as? String ?? $0 as? String }
            .map { SmartPaste.clean(tidy($0)) }.filter { !$0.isEmpty }
        draft.graphs = reader.graphs; draft.files = reader.files; draft.blocks = reader.blocks
        return draft
    }

    /// The headline with its italics, as the site sets it; its plain form when the two don't agree.
    private static func headline(_ doc: [String: Any]) -> String {
        let plain = SmartPaste.clean(tidy(doc["plainTitle"] as? String ?? ""))
        var reader = Reader()
        reader.plainBold = true
        reader.node(((doc["title"] as? [String: Any])?["root"] as? [String: Any]) ?? [:])
        reader.flush()
        let rich = reader.body.joined(separator: " ")
        if plain.isEmpty || normalized(rich) == normalized(plain), !rich.isEmpty { return rich }
        return Markup.escape(plain)
    }

    /// The names the page gives: the byline, its titles, and who took each picture.
    private static func fill(_ draft: inout Draft, from html: String) {
        let page = html.replacingOccurrences(of: "<!-- -->", with: "")
        draft.authors = names(in: page)
        draft.titles = bylineTitles(in: page, authors: draft.authors)
        // a credit line belongs to the picture set just before it
        let credits = photoCredits(in: page)
        for (i, p) in draft.story.photos.enumerated() where !p.staff.isEmpty {
            let key = fileKey(p.url.absoluteString)
            guard let credit = credits.first(where: { $0.image == key })?.credit else { continue }
            draft.story.photos[i].credit = credit
            // one photographer, one name: good for that person's other pictures in the story
            if p.staff.count == 1, let slash = credit.lastIndex(of: "/"), !credit[..<slash].contains(",") {
                draft.names[p.staff[0]] = String(credit[..<slash])
            }
        }
    }

    private static func finished(_ d: Draft, names extra: [Int: String]) -> Story {
        var s = d.story
        let known = d.names.merging(extra) { a, _ in a }
        var authors = d.authors
        if authors.isEmpty {         // no page: the staff by their own pages, then the names typed in
            authors = d.staffAuthors.compactMap { known[$0] } + d.writeIns
        }
        s.author = byline(authors)
        s.authorTitle = s.desk == .opinion && !d.titles.isEmpty ? combined(d.titles)
            : SmartPaste.defaultTitle(s.author, desk: s.desk, staff: Paper.settings.staff)

        var uncredited = 0
        for (i, p) in s.photos.enumerated() where p.credit.isEmpty {
            let staff = p.staff.compactMap { known[$0] }
            if !p.staff.isEmpty, staff.count == p.staff.count {
                s.photos[i].credit = staff.joined(separator: ", ") + "/The Polytechnic"
            } else if !p.writeIn.isEmpty {
                s.photos[i].credit = p.writeIn
            } else if !p.staff.isEmpty {
                uncredited += 1
            }
        }

        if d.authors.isEmpty, !d.staffAuthors.isEmpty {       // the page wasn't read: names from staff pages, if those answered
            s.leftOut.append(d.staffAuthors.contains(where: { known[$0] == nil }) ? "the byline" : "the titles under the byline")
        }
        if uncredited > 0 { s.leftOut.append(uncredited == 1 ? "the credit for 1 photo" : "the credit for \(uncredited) photos") }
        if d.graphs > 0 { s.leftOut.append(d.graphs == 1 ? "1 graph" : "\(d.graphs) graphs") }
        for f in d.files { s.leftOut.append("a file that isn't a picture (\(f))") }
        for b in d.blocks { s.leftOut.append("a part Typeset doesn't know (\(b))") }
        return s
    }

    /// "Ava Brook", "Ava Brook and Sam Rivera", "Ava Brook, Sam Rivera and Lee Park". Each name is kept whole,
    /// commas and all (a guest writer's "Jo Hale, Class of 2020" is one name).
    static func byline(_ names: [String]) -> String {
        let names = names.map { SmartPaste.clean($0) }.filter { !$0.isEmpty }
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    private static func ids(_ value: Any?) -> [Int] {
        if let n = value as? Int { return [n] }
        if let d = value as? [String: Any] { return (d["id"] as? Int).map { [$0] } ?? [] }
        if let list = value as? [Any] { return list.flatMap { ids($0) } }
        return []
    }

    // MARK: rich text

    /// Walks the site's rich text (Lexical) into paragraphs of the stored markup and the pictures set among them.
    /// Every node is read: one whose type isn't known gives up whatever text and pictures are inside it.
    private struct Reader {
        var body: [String] = []
        var photos: [WebPhoto] = []
        var graphs = 0, files: [String] = [], blocks: [String] = []
        /// A headline is all one weight, so its bold isn't marked.
        var plainBold = false

        private var run = NSMutableAttributedString()
        private var heading = 0
        private var marker: String?

        mutating func node(_ n: [String: Any]) {
            let kids = n["children"] as? [[String: Any]] ?? []
            switch n["type"] as? String {
            case "text":
                let format = n["format"] as? Int ?? 0
                append(n["text"] as? String ?? "", bold: (format & 1 != 0 || heading > 0) && !plainBold, italic: format & 2 != 0)
            case "tab":
                append(" ", bold: false, italic: false)
            case "linebreak":
                flush()                                  // a new line within a paragraph is a new paragraph in print
            case "link", "autolink":
                for k in kids { node(k) }                // the words of a link are words of the paragraph
            case "upload":
                flush()
                let fields = n["fields"] as? [String: Any]
                add(n["value"], caption: fields?["caption"] as? String, credit: fields?["credit"])
            case "block":
                flush()
                block(n["fields"] as? [String: Any] ?? [:])
            case "heading":
                flush(); heading += 1
                for k in kids { node(k) }
                flush(); heading -= 1
            case "listitem":
                flush()
                marker = "• "
                if let v = n["value"] as? Int, numbered.last == true { marker = "\(v). " }
                for k in kids { node(k) }
                flush(); marker = nil
            case "list":
                flush()
                numbered.append((n["listType"] as? String) == "number" || ((n["listType"] == nil) && (n["tag"] as? String) == "ol"))
                for k in kids { node(k) }
                flush(); numbered.removeLast()
            default:
                // a paragraph, a quote, a rule, a table and its cells, and anything the site adds later
                flush()
                for k in kids { node(k) }
                flush()
            }
        }
        private var numbered: [Bool] = []

        /// Ends the paragraph being read, if there is one.
        mutating func flush() {
            guard run.length > 0 else { return }
            let p = SmartPaste.clean(Markup.paragraphs(from: run).joined(separator: " "))
            run = NSMutableAttributedString()
            guard !Markup.plain(p).trimmingCharacters(in: .whitespaces).isEmpty else { return }
            body.append((marker ?? "") + p)
            marker = nil
        }

        private mutating func append(_ text: String, bold: Bool, italic: Bool) {
            let t = PolyWeb.tidy(text)
            guard !t.isEmpty else { return }
            run.append(NSAttributedString(string: t, attributes: [Markup.boldKey: bold, Markup.italicKey: italic]))
        }

        /// A block set in the copy: a gallery or a carousel of pictures, a graph.
        private mutating func block(_ fields: [String: Any]) {
            let kind = fields["blockType"] as? String ?? "block"
            let shared = fields["caption"] as? String          // under a whole gallery, in place of each picture's own
            let before = photos.count + files.count
            var seen = false
            for img in fields["images"] as? [[String: Any]] ?? [] {
                seen = true
                let own = (img["caption"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
                add(img["image"], caption: own.isEmpty ? shared : own, credit: img["credit"])
            }
            if kind == "graph" { graphs += 1; return }
            if seen { return }
            // a block Typeset hasn't met: any pictures or text in it still come, and the story says the block was there
            scavenge(fields)
            if photos.count + files.count == before { blocks.append(kind) }
        }

        /// Pictures and rich text anywhere inside a block's fields.
        private mutating func scavenge(_ value: Any) {
            if let d = value as? [String: Any] {
                if d["url"] is String, d["filename"] != nil || d["mimeType"] != nil || d["sizes"] != nil {
                    add(d, caption: nil, credit: nil)
                } else if let root = d["root"] as? [String: Any], root["children"] != nil {
                    node(root); flush()
                } else {
                    for k in d.keys.sorted() { scavenge(d[k] as Any) }
                }
            } else if let list = value as? [Any] {
                for v in list { scavenge(v) }
            }
        }

        /// A picture from the media library, with the caption set where it's used. One used twice comes once.
        mutating func add(_ media: Any?, caption: String?, credit: Any?) {
            guard let m = media as? [String: Any], let path = m["url"] as? String, let url = PolyWeb.mediaURL(path) else { return }
            let caption = SmartPaste.clean(PolyWeb.tidy(caption ?? ""))
            let id = m["id"] as? Int
            if let i = photos.firstIndex(where: { (id != nil && $0.media == id) || $0.url == url }) {
                if photos[i].caption.isEmpty { photos[i].caption = caption }
                return
            }
            let name = (m["filename"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url.lastPathComponent
            if let mime = m["mimeType"] as? String, !mime.isEmpty, !mime.hasPrefix("image/"), mime != "application/octet-stream" {
                if !files.contains(name) { files.append(name) }
                return
            }
            // who took it: the credit set where the picture is used, else the picture's photographer, else the name typed in
            var staff = PolyWeb.ids(credit)
            if staff.isEmpty { staff = PolyWeb.ids(m["photographer"]) }
            let writeIn = SmartPaste.clean(PolyWeb.tidy(m["writeInPhotographer"] as? String ?? ""))
            photos.append(WebPhoto(url: url, filename: name, caption: caption, credit: staff.isEmpty ? writeIn : "",
                                   media: id, staff: staff, writeIn: writeIn))
        }
    }

    /// Text as the site stores it, made fit to set: entities and tags left over from the old sites undone
    /// ("&shy;", "&#146;", "<p>"), invisible characters dropped, line ends and odd spaces made spaces.
    static func tidy(_ s: String) -> String {
        var t = s
        if t.contains("&") { t = unescaped(t) }
        if t.contains("<") {
            t = t.replacingOccurrences(of: #"</?(p|br|i|em|b|strong|u|span|div|a|font|img|sup|sub|h[1-6]|ul|ol|li|blockquote|center)(\s[^<>]*)?/?>"#,
                                       with: "", options: [.regularExpression, .caseInsensitive])
        }
        var out = String.UnicodeScalarView()
        for u in t.unicodeScalars {
            switch u.value {
            case 0x00AD, 0x200B, 0x200C, 0x2060, 0xFEFF: continue                         // soft hyphen, zero-width
            case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029, 0x09, 0xA0, 0x202F, 0x2007: out.append(" ")
            default: out.append(u)
            }
        }
        return String(out)
    }

    // MARK: the page

    /// Author names from the page's article data.
    private static func names(in html: String) -> [String] {
        let pattern = #"<script type="application/ld\+json">(.*?)</script>"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators) else { return [] }
        let ns = html as NSString
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            guard let data = ns.substring(with: m.range(at: 1)).data(using: .utf8),
                  let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (d["@type"] as? String)?.hasSuffix("Article") == true else { continue }
            var list: [String] = []
            if let many = d["author"] as? [[String: Any]] { list = many.compactMap { $0["name"] as? String } }
            else if let one = d["author"] as? [String: Any], let n = one["name"] as? String { list = [n] }
            return list.map { SmartPaste.clean(tidy($0)) }.filter { !$0.isEmpty }
        }
        return []
    }

    /// The italic titles under the byline ("Editor in Chief"), in the authors' order, each found by its author's name.
    private static func bylineTitles(in html: String, authors: [String]) -> [String] {
        let pattern = #"<a [^>]*href="/staff/[^"]*"[^>]*>([^<]*)</a>\s*</div>\s*<p class="[^"]*\bitalic\b[^"]*">([^<]+)</p>"#
        var pairs: [(name: String, title: String)] = []
        if let re = try? NSRegularExpression(pattern: pattern) {
            let ns = html as NSString
            for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                pairs.append((plainText(ns.substring(with: m.range(at: 1))), plainText(ns.substring(with: m.range(at: 2)))))
            }
        }
        let titles = authors.compactMap { a in pairs.first { $0.name == a && !$0.title.isEmpty }?.title }
        if !titles.isEmpty || !pairs.isEmpty { return titles }
        // the page set another way: the italic lines of the story's header, one per author
        let header = html.range(of: "article-body").map { String(html[..<$0.lowerBound]) } ?? html
        let loose = matches(#"<p class="[^"]*\bitalic\b[^"]*\btext-text-main\b[^"]*">([^<]+)</p>"#, in: header)
        return Array(loose.prefix(max(authors.count, 1)))
    }

    /// The credit lines on the page ("Sam Rivera/The Polytechnic", "Sam Rivera, Lee Park/The Polytechnic"), each
    /// with the picture it sits under: a run of staff links ending in the paper's name. A gallery sets its pictures
    /// in its own order and a photo feature prints the story twice, so a credit is matched by its picture, never
    /// by counting.
    private static func photoCredits(in html: String) -> [(image: String, credit: String)] {
        guard let credit = try? NSRegularExpression(pattern: #"(?:<a [^>]*href="/staff/[^"]*"[^>]*>[^<]*</a>(?:,\s*)?)+(?:/[^<]*)?"#),
              let img = try? NSRegularExpression(pattern: #"<img\b[^>]*?\ssrc="([^"]*)""#) else { return [] }
        let ns = html as NSString, all = NSRange(location: 0, length: ns.length)
        let images = img.matches(in: html, range: all).map { (at: $0.range.location, src: ns.substring(with: $0.range(at: 1))) }
        var out: [(image: String, credit: String)] = []
        for m in credit.matches(in: html, range: all) {
            let line = plainText(ns.substring(with: m.range))
            guard let slash = line.lastIndex(of: "/"), slash != line.startIndex, line.index(after: slash) != line.endIndex,
                  let image = images.last(where: { $0.at < m.range.location }) else { continue }
            out.append((fileKey(unescaped(image.src)), line))
        }
        return out
    }

    /// What names a picture's file, however its address is written: the page asks for it through the site's
    /// image resizer (/_next/image?url=…), the API gives it bare.
    private static func fileKey(_ address: String) -> String {
        var s = address
        if s.contains("/_next/image"), let c = URLComponents(string: s) ?? URLComponents(string: s.replacingOccurrences(of: " ", with: "%20")),
           let inner = c.queryItems?.first(where: { $0.name == "url" })?.value {
            s = inner
        }
        if let scheme = s.range(of: "://"), let slash = s[scheme.upperBound...].firstIndex(of: "/") { s = String(s[slash...]) }
        if let q = s.firstIndex(where: { $0 == "?" || $0 == "#" }), !s.hasPrefix("/api/media/file/") { s = String(s[..<q]) }
        var last = s
        for _ in 0..<3 {             // escaped once by the API's address, perhaps again by the page
            guard let d = last.removingPercentEncoding, d != last else { break }
            last = d
        }
        return last
    }

    /// A staff member's name from their own page, which answers to their number.
    private static func staffName(_ id: Int) async throws -> String? {
        let html = try await text(site.appendingPathComponent("staff/\(id)"))
        if let h1 = matches(#"<h1[^>]*>(.*?)</h1>"#, in: html).first, !h1.isEmpty { return h1 }
        guard let title = matches(#"<title>([^<]*)</title>"#, in: html).first,
              let bar = title.range(of: " | ") else { return nil }
        let name = String(title[..<bar.lowerBound])
        return name.isEmpty ? nil : name
    }

    private static func matches(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { plainText(ns.substring(with: $0.range(at: 1))) }
    }

    /// A piece of the page as text: tags and React's markers out, entities undone.
    private static func plainText(_ html: String) -> String {
        let raw = html.replacingOccurrences(of: "<!-- -->", with: "")
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return SmartPaste.clean(tidy(raw))
    }

    /// Latin-1's named entities in the order of their characters, from &nbsp; (160) to &yuml; (255).
    private static let latin1 = ("nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute "
        + "micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil "
        + "Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute "
        + "Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute "
        + "icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml")
        .split(separator: " ").map(String.init)

    private static let entities: [String: String] = {
        var m = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
                 "lsquo": "\u{2018}", "rsquo": "\u{2019}", "sbquo": "\u{201A}", "ldquo": "\u{201C}", "rdquo": "\u{201D}", "bdquo": "\u{201E}",
                 "ndash": "\u{2013}", "mdash": "\u{2014}", "hellip": "\u{2026}", "bull": "\u{2022}", "minus": "\u{2212}",
                 "prime": "\u{2032}", "Prime": "\u{2033}", "trade": "\u{2122}", "euro": "\u{20AC}", "dagger": "\u{2020}",
                 "Dagger": "\u{2021}", "permil": "\u{2030}", "lsaquo": "\u{2039}", "rsaquo": "\u{203A}", "OElig": "\u{0152}",
                 "oelig": "\u{0153}", "Scaron": "\u{0160}", "scaron": "\u{0161}", "Yuml": "\u{0178}", "circ": "\u{02C6}",
                 "tilde": "\u{02DC}", "ensp": " ", "emsp": " ", "thinsp": "\u{2009}", "zwnj": "", "zwj": "\u{200D}",
                 "pi": "\u{03C0}", "mu": "\u{03BC}", "alpha": "\u{03B1}", "beta": "\u{03B2}", "gamma": "\u{03B3}", "delta": "\u{03B4}",
                 "Delta": "\u{0394}", "lambda": "\u{03BB}", "sigma": "\u{03C3}", "Sigma": "\u{03A3}", "omega": "\u{03C9}",
                 "Omega": "\u{03A9}", "theta": "\u{03B8}", "phi": "\u{03C6}", "infin": "\u{221E}", "ne": "\u{2260}",
                 "le": "\u{2264}", "ge": "\u{2265}", "asymp": "\u{2248}", "rarr": "\u{2192}", "larr": "\u{2190}",
                 "frasl": "\u{2044}", "hearts": "\u{2665}"]
        for (i, name) in latin1.enumerated() { m[name] = String(Character(Unicode.Scalar(UInt8(160 + i)))) }
        return m
    }()

    /// What &#128;–&#159; mean on the web (Windows-1252's quotes and dashes), which is how the old site wrote them.
    private static let windows: [UInt32: UInt32] = [
        128: 0x20AC, 130: 0x201A, 131: 0x0192, 132: 0x201E, 133: 0x2026, 134: 0x2020, 135: 0x2021, 136: 0x02C6, 137: 0x2030,
        138: 0x0160, 139: 0x2039, 140: 0x0152, 142: 0x017D, 145: 0x2018, 146: 0x2019, 147: 0x201C, 148: 0x201D, 149: 0x2022,
        150: 0x2013, 151: 0x2014, 152: 0x02DC, 153: 0x2122, 154: 0x0161, 155: 0x203A, 156: 0x0153, 158: 0x017E, 159: 0x0178]

    /// HTML entities undone (&amp;, &#39;, &#x2019;, &eacute;).
    static func unescaped(_ s: String) -> String {
        guard s.contains("&") else { return s }
        func scalar(_ n: UInt32?) -> String? {
            guard let n, n != 0, let u = Unicode.Scalar(windows[n] ?? n) else { return nil }
            return String(Character(u))
        }
        var out = "", rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semi = after.prefix(10).firstIndex(of: ";") {
                let name = String(after[..<semi])
                var ch: String? = entities[name]
                if name.hasPrefix("#x") || name.hasPrefix("#X") { ch = scalar(UInt32(name.dropFirst(2), radix: 16)) }
                else if name.hasPrefix("#") { ch = scalar(UInt32(name.dropFirst())) }
                if let ch { out += ch; rest = after[after.index(after: semi)...]; continue }
            }
            out += "&"; rest = after
        }
        return out + rest
    }

    /// One title for a shared byline: "Senior Reporters" when they match, joined with "and" when they don't.
    private static func combined(_ titles: [String]) -> String {
        let distinct = titles.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if distinct.count == 1, titles.count > 1, let t = distinct.first,
           ["reporter", "editor", "writer", "columnist", "photographer", "contributor", "correspondent"].contains(where: { t.lowercased().hasSuffix($0) }) {
            return t + "s"
        }
        return distinct.count == 1 ? distinct[0] : distinct.joined(separator: " and ")
    }

    static func normalized(_ s: String) -> String {
        Markup.plain(s).lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}
