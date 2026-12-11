import Foundation
import Observation

/// One story on the website, as the search knows it.
struct WebEntry: Codable, Identifiable, Hashable {
    var slug: String
    var section: String
    var published: String              // as the site gives it (ISO 8601)
    var title: String
    var kicker: String
    var body: String                   // the copy as plain text
    var id: String { slug }

    var page: URL { PolyWeb.pageURL(section: section, published: published, slug: slug) }
    var date: Date? {
        let iso = ISO8601DateFormatter()
        for o: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]] {
            iso.formatOptions = o
            if let d = iso.date(from: published) { return d }
        }
        return nil
    }
    var words: Int { body.split(whereSeparator: { $0.isWhitespace }).count }
}

/// The last year of the website's stories, kept on this Mac so they can be searched as you type and added to the
/// issue: `website-stories.json` beside the issue. Read again from the site when it's more than a few minutes old.
@Observable
final class WebIndex {
    static let shared = WebIndex()

    private(set) var entries: [WebEntry] = []
    private(set) var updated: Date?
    private(set) var loading = false
    private(set) var problem: String?
    @ObservationIgnored private var keys: [String: Key] = [:]

    private struct Stored: Codable { var updated: Date; var entries: [WebEntry] }
    private struct Key { var title: String; var words: [String]; var body: String }

    private static var file: URL { IssueStore.supportDir.appendingPathComponent("website-stories.json") }

    init() {
        if let data = try? Data(contentsOf: Self.file), let s = try? IssueStore.decoder().decode(Stored.self, from: data) {
            set(s.entries); updated = s.updated
        }
    }

    private func set(_ e: [WebEntry]) {
        entries = e
        keys = Dictionary(e.map { ($0.slug, Key(title: Self.fold($0.title), words: Self.words($0.title + " " + $0.kicker), body: Self.fold($0.body))) },
                          uniquingKeysWith: { a, _ in a })
    }

    /// Read the year's stories from the website, unless that was done in the last ten minutes (or `force`).
    @MainActor
    func refresh(force: Bool = false) async {
        guard !loading, PolyWeb.enabled else { return }
        if !force, let u = updated, Date().timeIntervalSince(u) < 600, !entries.isEmpty { return }
        loading = true
        defer { loading = false }
        do {
            let since = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date().addingTimeInterval(-366 * 86400)
            let docs = try await PolyWeb.published(since: since)
            let found = docs.compactMap { d -> WebEntry? in
                guard let slug = d["slug"] as? String, !slug.isEmpty, let title = d["plainTitle"] as? String else { return nil }
                return WebEntry(slug: slug, section: d["section"] as? String ?? "news", published: d["publishedDate"] as? String ?? "",
                                title: PolyWeb.tidy(title), kicker: PolyWeb.tidy(d["kicker"] as? String ?? ""), body: d["plainContent"] as? String ?? "")
            }
            set(found)
            updated = Date()
            problem = nil
            if let data = try? IssueStore.encoder().encode(Stored(updated: Date(), entries: found)) { try? data.write(to: Self.file, options: .atomic) }
        } catch {
            problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    // MARK: search

    /// Lower case, accents and punctuation gone, one space between words.
    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "[’']", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
    static func words(_ s: String) -> [String] { fold(s).split(separator: " ").map(String.init) }

    /// How well one typed word matches one word of a headline: the word itself, its start, a piece of it, or a
    /// near miss (a letter wrong, missing or swapped; two in a long word).
    static func closeness(_ q: String, _ w: String) -> Double {
        if q == w { return 1 }
        if w.hasPrefix(q) { return q.count >= 2 ? 0.9 : 0.5 }
        if q.count >= 3, w.contains(q) { return 0.7 }
        guard q.count >= 4 else { return 0 }
        let allowed = q.count >= 8 ? 2 : 1
        // against the whole word, and against its start (a word still being typed)
        let whole = distance(q, w, limit: allowed)
        let start = distance(q, String(w.prefix(q.count)), limit: allowed)
        let d = min(whole, start)
        return d <= allowed ? 0.6 - 0.1 * Double(d - 1) : 0
    }

    /// Edit distance (insert, delete, replace, swap neighbours), given up once it passes `limit`.
    static func distance(_ a: String, _ b: String, limit: Int) -> Int {
        let x = Array(a), y = Array(b)
        if abs(x.count - y.count) > limit { return limit + 1 }
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var prev2 = [Int](repeating: 0, count: y.count + 1)
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + [Int](repeating: 0, count: y.count)
            var best = cur[0]
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
                if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] { cur[j] = min(cur[j], prev2[j - 2] + 1) }
                best = min(best, cur[j])
            }
            if best > limit { return limit + 1 }
            prev2 = prev; prev = cur
        }
        return prev[y.count]
    }

    /// The stories that fit what was typed, best first. The headline counts for most: every typed word is looked
    /// for among its words, near misses allowed. The copy counts for a little: typed words found in it, and the
    /// whole phrase found in it counts for more. With nothing typed, the newest.
    func search(_ query: String, limit: Int = 40) -> [WebEntry] {
        let q = Self.words(query)
        guard !q.isEmpty else { return Array(entries.prefix(limit)) }
        let phrase = Self.fold(query)
        var scored: [(Double, Int)] = []
        for (n, e) in entries.enumerated() {
            guard let k = keys[e.slug] else { continue }
            var head = 0.0, hit = 0
            for w in q {
                let best = k.words.reduce(0.0) { max($0, Self.closeness(w, $1)) }
                head += best
                if best > 0 { hit += 1 }
            }
            head /= Double(q.count)
            if k.title.contains(phrase) { head += 0.5 }
            let inBody = q.filter { $0.count >= 3 && k.body.contains($0) }.count
            var body = 0.25 * Double(inBody) / Double(q.count)
            if phrase.count >= 6, k.body.contains(phrase) { body += 0.2 }
            // every typed word has to land somewhere: in the headline, or in the copy
            let landed = q.allSatisfy { w in k.words.contains { Self.closeness(w, $0) > 0 } || (w.count >= 3 && k.body.contains(w)) }
            guard landed, head + body > 0.2 else { continue }
            scored.append((head * (hit == q.count ? 1.2 : 1) + body, n))
        }
        return scored.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.prefix(limit).map { entries[$0.1] }
    }
}
