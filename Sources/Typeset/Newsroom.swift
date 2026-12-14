import AppKit
import CryptoKit
import Observation

/// Newsroom's stories, read from its own fields with the account Cloud Sync is signed in to. A story comes as the same
/// `PolyWeb.Story` the website gives, so the search, Sync and Add treat the two alike; the website itself is asked only
/// about stories Newsroom doesn't have.
///
/// Which article came from which story is kept on the server by the article's id, never in the issue, so the Mac and
/// Typeset in the browser follow the same one (lib/placements.js and public/ts/secure.js in typeset-cloud).
@Observable
final class Newsroom {
    static let shared = Newsroom()

    /// A story as the search knows it.
    struct Entry: Decodable, Hashable {
        var id: String, title: String, kicker: String
        var section: String?
        var status: String
        var `private`: Bool
        var words: Int
        var updated: Double                  // milliseconds
        var authors: [String]
        /// Its address on the website ("/news/2026/10/slug") and since when, once it's published there.
        var live: String?, published: String?
        var slug: String? { live.flatMap { $0.split(separator: "/").last.map(String.init) } }
    }

    /// The version of a story an article's words are.
    struct Version: Codable, Hashable { var rev: Int; var hash: String }
    struct Tie: Decodable {
        var article: String, file: String, project: String, title: String, page: String
        var rev: Int, hash: String
        var body: String?
        var at: String
        var now: Version
    }
    /// What a story that was read says about where it came from.
    struct Origin: Hashable, Sendable {
        var project: String, page: String, title: String
        var rev: Int, hash: String
        var isPrivate: Bool
    }

    private(set) var stories: [Entry] = []
    private(set) var ties: [String: [Tie]] = [:]           // by article
    private(set) var problem: String?
    /// Private stories the person has said may go into an issue, since the app was opened.
    @ObservationIgnored private var agreed: Set<String> = []

    static var api: CloudAPI? {
        guard let server = CloudSync.server, let token = CloudSync.shared.token else { return nil }
        return CloudAPI(server: server, token: token)
    }
    static var ready: Bool { api != nil }
    /// A story's page in Newsroom, or Newsroom's home: it's at the same address as the server, under /secure.
    static func address(_ project: String? = nil) -> URL? {
        guard let server = CloudSync.server, var c = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        c.path = "/secure"
        if let project { c.queryItems = [URLQueryItem(name: "p", value: project)] }
        return c.url
    }

    // MARK: what there is

    /// The stories this person may see. Throws when Newsroom doesn't answer; signed out, there are none.
    @MainActor
    func refresh() async throws {
        guard let api = Self.api else { stories = []; ties = [:]; problem = nil; return }
        struct Reply: Decodable { var stories: [Entry] }
        do {
            let r: Reply = try await api.get("/secure/place/stories")
            if r.stories != stories { stories = r.stories }
            problem = nil
        } catch {
            problem = CloudAPI.failure(error).reason
            // a server from before the app could ask has no stories to give: the website is all there is
            if problem == "not allowed" { problem = nil; stories = []; ties = [:]; return }
            throw error
        }
    }

    /// Which stories these articles are, and how those stories are now.
    @MainActor
    func follow(_ articles: [Article]) async throws {
        guard let api = Self.api, !articles.isEmpty else { return }
        guard !stories.isEmpty else { return }
        struct Reply: Decodable { var placements: [Tie] }
        var found: [String: [Tie]] = [:]
        let ids = articles.map(\.id.uuidString)
        for i in stride(from: 0, to: ids.count, by: 100) {
            let r: Reply = try await api.get("/secure/placements?articles=" + ids[i..<min(i + 100, ids.count)].joined(separator: ","))
            for t in r.placements { found[t.article.uppercased(), default: []].append(t) }
        }
        for id in ids { ties[id] = found[id] }
    }

    /// The story an article came from, as the article stands: the last time it was brought in that the article has
    /// seen, so after an undo it's the time before.
    func tie(_ a: Article, file: String?) -> Tie? {
        let at = Self.stamp(a.updated)
        let all = (ties[a.id.uuidString] ?? []).filter { $0.at <= at }
        let own = all.filter { $0.file == file }
        return (own.isEmpty ? all : own).max { $0.at < $1.at }
    }

    /// Newsroom's story for an article: the one it came from, else the one published at its link, else the only one
    /// with its headline. An article linked to a story on the website that Newsroom doesn't have isn't one of its.
    func story(for a: Article, file: String?) -> String? {
        if let t = tie(a, file: file) { return t.project }
        if let slug = PolyWeb.slug(in: a.source) { return published(at: slug)?.id }
        let wanted = PolyWeb.normalized(a.headline)
        guard !wanted.isEmpty else { return nil }
        let same = stories.filter { PolyWeb.normalized(Markup.escape($0.title)) == wanted }
        return same.count == 1 ? same[0].id : nil
    }
    func published(at slug: String) -> Entry? { stories.first { $0.slug == slug } }

    // MARK: one story

    static func story(_ id: String, page: String? = nil) async throws -> PolyWeb.Story {
        guard let api else { throw CloudFailure.signedOut }
        let s: Whole = try await api.get("/secure/place/story/\(id)" + (page.map { "?page=" + $0 } ?? ""))
        return s.story(api)
    }

    /// A story as the server gives it.
    struct Whole: Decodable {
        struct Run: Decodable { var text: String; var bold: Bool; var italic: Bool }
        struct Picture: Decodable { var id: String, name: String, type: String, caption: String, credit: String; var sha: String? }
        var project: String, page: String, title: String
        var `private`: Bool
        var kicker: String?, section: String?, lead: String?, live: String?
        var authors: [String]
        var rev: Int, hash: String
        var graphs: Int?
        var paragraphs: [[Run]]
        var photos: [Picture]

        func story(_ api: CloudAPI) -> PolyWeb.Story {
            let desk: Desk = switch section { case "Sports": .sports; case "Features": .features; case "Opinion": .opinion; default: .news }
            let author = PolyWeb.byline(authors.map(Markup.escape))
            // the lead first, as it's the first photo that leads
            let pictures = (photos.filter { $0.id == lead } + photos.filter { $0.id != lead }).filter { $0.sha != nil }
            var s = PolyWeb.Story(
                page: live.map { PolyWeb.site.appendingPathComponent($0) }, desk: desk, headline: Markup.escape(SmartPaste.clean(title)),
                kicker: Markup.escape(SmartPaste.clean(kicker ?? "")), author: author,
                authorTitle: SmartPaste.defaultTitle(author, desk: desk, staff: Paper.settings.staff),
                body: paragraphs.compactMap(Self.markup),
                photos: pictures.map { p in
                    PolyWeb.WebPhoto(url: api.request("GET", "/secure/files/\(p.id)/data").url!, filename: p.filename, caption: p.caption, credit: p.credit,
                                     file: p.id, sha: p.sha)
                })
            let lost = photos.filter { $0.sha == nil }
            if !lost.isEmpty { s.leftOut.append(lost.map(\.name).joined(separator: ", ")) }
            if let g = graphs, g > 0 { s.leftOut.append(g == 1 ? "1 graph" : "\(g) graphs") }
            s.origin = Origin(project: project, page: page, title: title, rev: rev, hash: hash, isPrivate: `private`)
            return s
        }

        /// One paragraph of runs as the stored markup; nil when nothing is in it.
        static func markup(_ runs: [Run]) -> String? {
            let text = NSMutableAttributedString()
            for r in runs { text.append(NSAttributedString(string: r.text, attributes: [Markup.boldKey: r.bold, Markup.italicKey: r.italic])) }
            let p = SmartPaste.clean(Markup.paragraphs(from: text).first ?? "")
            return p.isEmpty ? nil : p
        }
    }

    /// A picture's bytes, whole.
    static func data(_ url: URL) async throws -> Data {
        guard let api else { throw CloudFailure.signedOut }
        var r = URLRequest(url: url)
        r.setValue("Bearer " + (api.token ?? ""), forHTTPHeaderField: "Authorization")
        let (data, response) = try await CloudAPI.session.data(for: r)
        try CloudAPI.check((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        return data
    }

    // MARK: keeping the tie

    /// Everyone can open an issue, so before a private story goes into one it's asked. Answers whether it may.
    @MainActor
    func mayOpen(_ origin: Origin) -> Bool {
        guard origin.isPrivate, !agreed.contains(origin.project) else { return true }
        let alert = NSAlert()
        alert.messageText = "“\(origin.title)” is private. Show it to everyone who can open this issue?"
        alert.addButton(withTitle: "Place It")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        agreed.insert(origin.project)
        return true
    }

    /// Writes down that an article is this version of a story, here at once and then on the server.
    @MainActor
    func remember(_ a: Article, is o: Origin, file: String?, newer: Bool) {
        let id = a.id.uuidString, at = Self.stamp(a.updated), file = file ?? id
        if let t = tie(a, file: file), t.project == o.project, t.hash == o.hash { return }
        let mark = Self.mark(a.body)
        ties[id, default: []].append(Tie(article: id, file: file, project: o.project, title: o.title, page: o.page, rev: o.rev, hash: o.hash, body: mark, at: at,
                                         now: Version(rev: o.rev, hash: o.hash)))
        let said: [String: Any] = ["article": id, "file": file, "project": o.project, "page": o.page, "rev": o.rev, "hash": o.hash, "at": at, "body": mark,
                                   "newer": newer, "open": o.isPrivate]
        guard let api = Self.api, let body = try? JSONSerialization.data(withJSONObject: said) else { return }
        Task {
            for wait in [0, 2, 10] {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                if let (_, status) = try? await api.send("POST", "/secure/place", body: body), status < 500 { return }
            }
        }
    }

    /// A time as the issue's file has it, which is what the ties go by.
    static func stamp(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }

    /// What an article's words come to, the same as the browser works out: the SHA-1 of them as JSON.
    static func mark(_ body: [String]) -> String {
        Insecure.SHA1.hash(data: Data(("[" + body.map(quoted).joined(separator: ",") + "]").utf8)).map { String(format: "%02x", $0) }.joined()
    }
    /// A string as JavaScript's JSON.stringify writes it.
    private static func quoted(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x09: out += "\\t"
            case 0x0A: out += "\\n"
            case 0x0C: out += "\\f"
            case 0x0D: out += "\\r"
            case 0..<0x20: out += String(format: "\\u%04x", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }
}

extension Newsroom.Whole.Picture {
    /// The picture's name with its ending.
    var filename: String {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
        return safe.range(of: #"\.\w{2,5}$"#, options: .regularExpression) != nil ? safe : safe + "." + (type.split(separator: "/").last.map(String.init) ?? "jpeg")
    }
}
