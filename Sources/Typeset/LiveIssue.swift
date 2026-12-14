import AppKit
import Observation

// The line from this window to everybody else who has the same issue open: Newsroom in a browser, other Macs. What's
// done here goes up one change at a time; what the others do comes down a stream that's held open, and goes into the
// window where it belongs, round whatever is being typed. The server keeps the order and saves the versions
// (`lib/together.js` there); what a change is, is in Together.swift.

/// Somebody else in the issue, and where in it they are.
struct Peer: Identifiable, Equatable {
    struct At: Equatable {
        var step: String?, story: String?, field: String?, index = 0, length = 0, page: String?, items: [String] = []
        init?(_ j: J?) {
            guard let j, j.object != nil else { return nil }
            step = j["step"]?.string; story = j["story"]?.string; field = j["field"]?.string; page = j["page"]?.string
            index = j["index"]?.int ?? 0; length = j["length"]?.int ?? 0; items = j["items"]?.list?.compactMap(\.string) ?? []
        }
    }
    var id: Int, user: String, name: String, color: NSColor, at: At?
    var first: String { name.split(separator: " ").first.map(String.init) ?? name }
    var initials: String { name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased() }
    init?(_ j: J) {
        guard let n = j["n"]?.int else { return nil }
        id = n; user = j["user"]?.string ?? ""; name = j["name"]?.string ?? ""; at = At(j["at"])
        let hex = Int((j["color"]?.string ?? "").dropFirst(), radix: 16) ?? 0x2B6CB0
        color = NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

/// The issue as it travels: JSON, its pictures by the names the server has them under.
struct LiveCodec {
    private(set) var names: [String: String] = [:]          // the name a picture goes by → where it is on this Mac
    private(set) var paths: [String: String] = [:]          // and back

    init(names: [String: String] = [:]) { for (n, p) in names { pair(n, p) } }
    mutating func pair(_ name: String, _ path: String) { names[name] = path; paths[path] = name }

    static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    static func plain(_ issue: Issue) -> J { (try? encoder.encode(issue)).flatMap { J.read($0, seed: true) } ?? .null }
    static func issue(_ j: J) -> Issue? { try? IssueStore.decoder().decode(Issue.self, from: j.data(seed: true)) }

    private static func pictures(_ j: J, _ f: (_ id: String?, _ path: String) -> String) -> J {
        func each(_ l: J?) -> J? {
            l?.list.map { .arr($0.map { p in p["path"]?.string.map { p.with("path", .str(f(p["id"]?.string, $0))) } ?? p }) }
        }
        var j = j
        if let l = j["articles"]?.list { j = j.with("articles", .arr(l.map { a in each(a["photos"]).map { a.with("photos", $0) } ?? a })) }
        if let x = each(j["extras"]) { j = j.with("extras", x) }
        return j
    }
    private static func isLocal(_ p: String) -> Bool { !p.isEmpty && !p.hasPrefix("media:") && !p.hasPrefix("seed:") }

    /// The issue as it travels, and the pictures in it that the server hasn't got a name for yet.
    func encode(_ issue: Issue) -> (J, new: [String]) {
        var new: [String] = []
        let j = Self.pictures(Self.plain(issue)) { _, p in
            guard Self.isLocal(p) else { return p }
            if let n = paths[p] { return "media:" + n }
            if !new.contains(p) { new.append(p) }
            return p
        }
        return (j, new)
    }
    /// And as the window has it.
    mutating func decode(_ raw: J) -> Issue? {
        var found: [String] = []
        _ = Self.pictures(raw) { _, p in if p.hasPrefix("media:") { found.append(String(p.dropFirst(6))) }; return p }
        for n in found where names[n] == nil { pair(n, Self.place(n, sha: raw["$media"]?[n]?.string)) }
        return Self.issue(Self.pictures(raw) { _, p in p.hasPrefix("media:") ? names[String(p.dropFirst(6))] ?? p : p })
    }
    /// The pictures named in `raw` that aren't on this Mac: their names, checksums and where they'd go.
    mutating func missing(in raw: J) -> [(sha: String, to: URL)] {
        var out: [String: (String, URL)] = [:]
        var found: [String] = []
        _ = Self.pictures(raw) { _, p in if p.hasPrefix("media:") { found.append(String(p.dropFirst(6))) }; return p }
        for n in found {
            guard let sha = raw["$media"]?[n]?.string else { continue }
            if names[n] == nil { pair(n, Self.place(n, sha: sha)) }
            if let p = names[n], !FileManager.default.fileExists(atPath: p) { out[n] = (sha, URL(fileURLWithPath: p)) }
        }
        return Array(out.values)
    }
    private static func place(_ name: String, sha: String?) -> String {
        let own = sha.map { String($0.prefix(8)) + "-" } ?? ""
        let safe = name.replacingOccurrences(of: "/", with: "-")
        return IssueStore.mediaDir.appendingPathComponent(safe.hasPrefix(own) ? safe : own + safe).path
    }
    /// A file's pictures were given places of their own when it was opened: which is which goes by the photos they're in.
    mutating func match(_ raw: J, _ issue: Issue) {
        var here: [String: String] = [:]
        for p in issue.articles.flatMap(\.photos) { here[p.id.uuidString] = p.path }
        for x in issue.extras { here[x.id.uuidString] = x.path }
        var pairs: [(String, String)] = []
        _ = Self.pictures(raw) { id, p in
            if p.hasPrefix("media:"), let id, let local = here[id.uppercased()], Self.isLocal(local) { pairs.append((String(p.dropFirst(6)), local)) }
            return p
        }
        for (n, p) in pairs where names[n] == nil { pair(n, p) }
    }

    /// What two changes to an issue come to together, both made from `was`.
    static func merged(was: Issue, theirs: Issue, mine: Issue, give: Bool = false) -> Issue? {
        issue(Merge.merge3(plain(was), plain(theirs), plain(mine), give: give))
    }
}

/// What's kept on this Mac about a file that's edited together, beside the work itself: the last of the server's that
/// this copy had, so that whatever was done here since can be told from it, however long it's been.
enum LiveKept {
    struct Copy { var together: Together; var mine: J; var names: [String: String]; var left: Bool; var file = ""
        /// The working copy (issue.json) it was written beside.
        var beside = "" }
    /// The file as it is on the disk, told by its size and date.
    static func look(_ path: String) -> String { CloudEngine.stat(path).map { "\($0.size) \($0.modified)" } ?? "" }
    static var dir: URL { IssueStore.supportDir.appendingPathComponent("Live", isDirectory: true) }
    private static func file(_ id: String) -> URL { dir.appendingPathComponent(id + ".json") }
    private static func mark(_ id: String) -> URL { dir.appendingPathComponent(id + ".waiting") }
    static func exists(_ id: String) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }
    /// There's work in it the server hasn't had.
    static func waits(_ id: String) -> Bool { FileManager.default.fileExists(atPath: mark(id).path) }
    static func drop(_ id: String) { for u in [file(id), mark(id)] { try? FileManager.default.removeItem(at: u) } }

    static func write(_ id: String, _ c: Copy) {
        let t = c.together, waits = t.waiting(c.mine)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if waits { try? Data().write(to: mark(id)) }
        let j = J.obj(["client": .str(t.client), "base": t.base, "rev": .num(Double(t.rev)), "seq": .num(Double(t.seq)), "left": .bool(c.left), "file": .str(c.file), "beside": .str(look(IssueStore.saveURL.path)), "names": .obj(c.names.mapValues(J.str)),
                       "mine": waits ? c.mine : .null, "sent": t.sent.map { .obj(["seq": .num(Double($0.seq)), "rev": .num(Double($0.rev)), "ops": .arr($0.ops.map(\.json))]) } ?? .null])
        try? j.data().write(to: file(id), options: .atomic)
        if !waits { try? FileManager.default.removeItem(at: mark(id)) }
    }
    /// The file has been written from the window, or looked at by a pass: that's how it is now.
    /// `beside`: so has the working copy.
    static func saw(_ id: String, _ path: String, beside: Bool = false) {
        guard let d = try? Data(contentsOf: file(id)), let j = J.read(d) else { return }
        let now = (look(path), beside ? look(IssueStore.saveURL.path) : j["beside"]?.string ?? "")
        guard j["file"]?.string != now.0 || j["beside"]?.string != now.1 else { return }
        try? j.with("file", .str(now.0)).with("beside", .str(now.1)).data().write(to: file(id), options: .atomic)
    }
    static func read(_ id: String) -> Copy? {
        guard let d = try? Data(contentsOf: file(id)), let j = J.read(d), let client = j["client"]?.string, let base = j["base"], base.object != nil else { return nil }
        let sent = j["sent"].flatMap { s in s["seq"]?.int.map { Together.Sent(seq: $0, ops: Step.list(s["ops"]), rev: s["rev"]?.int ?? 0) } }
        let mine = j["mine"].flatMap { $0.object == nil ? nil : $0 }
        return Copy(together: Together(client: client, base: base, rev: j["rev"]?.int ?? 0, seq: j["seq"]?.int ?? 0, sent: sent), mine: mine ?? base,
                    names: (j["names"]?.object ?? [:]).compactMapValues(\.string), left: j["left"].map { $0 == .bool(true) } ?? false, file: j["file"]?.string ?? "", beside: j["beside"]?.string ?? "")
    }
}

/// Who and what the window shows of it.
@Observable
final class LiveIssue {
    static let shared = LiveIssue()
    enum Phase { case complete, saving, local }
    /// Everybody else with this issue open, each window its own.
    var peers: [Peer] = []
    /// Everybody else's mouse, where it's on a page.
    var spots: [Int: Spot] = [:]
    struct Spot: Equatable { var page: String, x: Double, y: Double, at = Date() }
    /// What has become of the work, while the issue is edited together; nil when it isn't.
    var phase: Phase?
    @ObservationIgnored private(set) var line: LiveLine?
    /// The issue as it came out of the file just opened, until its line is.
    @ObservationIgnored private var opened: Issue?
    /// The file as it was when that was read out of it.
    @ObservationIgnored private var openedFile = ""
    func reading(_ issue: Issue, from file: String) { opened = issue; openedFile = file }
    func forgetOpened() { opened = nil; launched = nil }
    /// The working copy the app started with.
    @ObservationIgnored private var launched: (issue: Issue, look: String)?
    func launching(_ issue: Issue) { launched = (issue, LiveKept.look(IssueStore.saveURL.path)) }
    @ObservationIgnored private var leaving: [String: LiveLine] = [:]
    /// Files the server wouldn't open a line for (an older server, a file deleted there): saved the ordinary way.
    @ObservationIgnored private var refused: Set<String> = []

    /// One face for each person, whatever they have open.
    var faces: [Peer] {
        let me = CloudSync.shared.user?.id
        var seen: Set<String> = []
        return peers.filter { $0.user != me && seen.insert($0.user).inserted }
    }

    /// Whether this file, open in the window, is one whose changes go as they're made: not for a sync pass to send or bring down.
    func takes(_ path: String?) -> Bool {
        guard let path, let store = CloudSync.shared.store, !store.isEditingTemplate, let e = CloudSync.shared.ledger.files[path] else { return false }
        return e.rev > 0 && !refused.contains(e.id)
    }
    /// The version of it on the server that the window is at.
    func version(of path: String) -> Int? { line?.path == path ? line?.savedAs?.version : nil }

    /// Called whenever the open issue, its file or the account may be another: opens the line there should be.
    func check() {
        let cloud = CloudSync.shared
        guard let store = cloud.store, let server = CloudSync.server, let token = cloud.token, !store.isEditingTemplate,
              let path = store.fileURL?.standardizedFileURL.path, let e = cloud.ledger.files[path], e.rev > 0, !refused.contains(e.id) else { leave(); return }
        if let line, line.id == e.id { line.path = path; LiveKept.saw(e.id, path); opened = nil; return }
        if cloud.running { return }                          // it's on its way up: asked again after
        leave()
        leaving.removeValue(forKey: e.id)?.end()
        // the app was stopped before the working copy had caught up with what's kept: what's kept is the newer
        if opened == nil, let l = launched, let c = LiveKept.read(e.id), c.beside != l.look { opened = l.issue; openedFile = c.file }
        launched = nil
        if let was = opened {
            // a newer version was brought down into it after it was read: that's what the window is made from, not what it was
            // before, which would put everybody's work back
            if !LiveKept.exists(e.id), openedFile != LiveKept.look(path), let fresh = try? IssueFile.read(URL(fileURLWithPath: path), mediaDir: IssueStore.mediaDir) {
                if var now = LiveCodec.issue(Merge.apply(LiveCodec.plain(fresh), Merge.diff(LiveCodec.plain(was), LiveCodec.plain(store.issue)))) {
                    now.stage = store.issue.stage
                    store.heard(now, was: store.issue, writer: nil)
                }
                opened = fresh
            }
        }
        let l = LiveLine(id: e.id, path: path, version: e.rev, api: CloudAPI(server: server, token: token), store: store, opened: opened)
        opened = nil
        line = l
        phase = .saving
        l.dial()
    }
    /// The window goes on to something else. What hasn't been sent yet still goes.
    func leave() {
        guard let l = line else { return }
        line = nil
        peers = []
        spots = [:]
        phase = nil
        leaving[l.id] = l
        l.leave { [weak self, weak l] in if let l, self?.leaving[l.id] === l { self?.leaving[l.id] = nil } }
    }
    func refuse(_ id: String) { refused.insert(id); if line?.id == id { line?.end(); line = nil; peers = []; spots = [:]; phase = nil } ; LiveKept.drop(id); CloudSync.shared.kick() }
    func isOpen(_ id: String) -> Bool { line?.id == id || leaving[id] != nil }

    func touched() { line?.soon() }
    func moved() { line?.whereabouts() }
    /// The working copy has been written: what's kept goes with it. Out of reach of the server (signed out, say) the window still
    /// goes on from what was kept, so it's only said which working copy that is.
    func saved() {
        if let line { line.keep(); return }
        guard opened == nil, launched == nil, let path = CloudSync.shared.store?.fileURL?.standardizedFileURL.path, let e = CloudSync.shared.ledger.files[path] else { return }
        LiveKept.saw(e.id, path, beside: true)
    }
    /// A file being opened that was edited together before: what was kept of it, which is newer than the file, that's only
    /// written now and then. Nil when there's nothing kept, or something else has changed the file since.
    func kept(_ path: String, file: String) -> Issue? {
        guard let e = CloudSync.shared.ledger.files[path], let c = LiveKept.read(e.id) else { return nil }
        if !LiveKept.waits(e.id), c.file != file { LiveKept.drop(e.id); return nil }
        var codec = LiveCodec(names: c.names)
        return codec.decode(c.mine)
    }
}

final class LiveLine {
    let id: String
    var path: String
    private let api: CloudAPI
    private weak var store: IssueStore?
    private var together: Together?
    private var codec = LiveCodec()
    /// The window's issue as it travels, what this build can't read kept in it; that issue as this build writes it; and
    /// the issue itself, as they were when last compared.
    private var raw: J?, shadow = J.null, seen: Issue?
    private var new: [String] = []
    private let version: Int
    private var leftSeq: Int?, left: J?
    private var online = false, ended = false, polling = false
    private var refusals = 0, tries = 0, k = 0, turn = 0
    private var told: J?
    private var held: [J] = [], working = false, uploading = false
    private var flushTimer: Timer?, ticker: Timer?, mouser: Timer?, slow: Timer?
    private var stream: Task<Void, Never>?
    private var gone: (() -> Void)?
    fileprivate var savedAs: (version: Int, signature: String)?
    private let client: String
    private var reopened: J?

    init(id: String, path: String, version: Int, api: CloudAPI, store: IssueStore, opened: Issue?) {
        self.id = id; self.path = path; self.version = version; self.api = api; self.store = store
        if let c = LiveKept.read(id) {
            client = c.together.client
            together = c.together
            codec = LiveCodec(names: c.names)
            raw = c.mine
            if let i = codec.decode(c.mine) { shadow = codec.encode(i).0 }
            // what's kept is newer than the file, which is only written now and then: it's the one shown, with anything
            // done in the moment since the file was opened
            if let opened { reopened = LiveCodec.plain(opened) }
            // had the server heard from this window after that was written, it had all of it: a change holds everything up to then
            leftSeq = c.together.seq; left = c.mine
        } else { client = "mac-" + UUID().uuidString }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.pump(); self?.whereabouts(); self?.stillness() }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
        let m = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.mouse() }
        RunLoop.main.add(m, forMode: .common)
        mouser = m
        if let was = reopened, let kept = raw {
            reopened = nil
            let here = Merge.diff(was, LiveCodec.plain(store.issue))
            put(Merge.apply(kept, here), writer: nil)
        }
    }

    // MARK: the line

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 25                    // the server says something every ten seconds
        c.timeoutIntervalForResource = 7 * 86400
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: c)
    }()
    private var query: String { "client=\(client)&page=\(id)" }

    func dial() {
        guard !ended else { return }
        turn += 1
        let turn = turn, q = query + (together == nil ? "&rev=\(version)" : ""), polls = polling
        stream?.cancel()
        var request = api.request("GET", polls ? "/together/poll?\(q)" : "/together/stream?\(q)")
        request.timeoutInterval = polls ? 40 : 25
        let api = api
        stream = Task.detached(priority: .userInitiated) { [weak self] in
            func take(_ d: Data) async -> Bool {
                guard let j = J.read(d) else { return false }
                return await MainActor.run { guard let self, self.turn == turn else { return false }; self.take(j); return true }
            }
            do {
                if polls {
                    while !Task.isCancelled {
                        let (d, r) = try await Self.session.data(for: request)
                        guard (r as? HTTPURLResponse)?.statusCode == 200, let all = J.read(d)?.list else { throw URLError(.badServerResponse) }
                        for m in all { _ = await take(m.data()) }
                        request = api.request("GET", "/together/poll?\(q)&more"); request.timeoutInterval = 40
                    }
                } else {
                    let (bytes, r) = try await Self.session.bytes(for: request)
                    let status = (r as? HTTPURLResponse)?.statusCode ?? 0
                    if status == 404 || status == 403 { await MainActor.run { if let self, self.turn == turn { LiveIssue.shared.refuse(self.id); self.end() } }; return }
                    if status == 401 { await MainActor.run { CloudSync.shared.kick() } }
                    guard status == 200 else { throw URLError(.badServerResponse) }
                    // line by line, at the line feeds and nowhere else: words may have the others in them
                    var buffer = Data()
                    for try await b in bytes {
                        if b != 0x0A { buffer.append(b); continue }
                        if buffer.starts(with: Array("data: ".utf8)) { _ = await take(buffer.dropFirst(6)) }
                        buffer.removeAll(keepingCapacity: true)
                    }
                }
            } catch {}
            await MainActor.run { if let self, self.turn == turn { self.again() } }
        }
        // open, yet nothing has come through: something on the way is saving it up
        if !polls { DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in if let self, self.turn == turn, !self.online, !self.ended, self.reached { self.polling = true; self.dial() } } }
    }
    /// Whether the server answers at all, as the ordinary passes find.
    private var reached: Bool { if case .problem = CloudSync.shared.state { false } else { true } }

    private func again() {
        guard !ended else { return }
        turn += 1
        stream?.cancel()
        online = false
        held = []
        tries += 1
        say()
        let wait = refusals > 2 ? min(30, 0.25 * pow(2, Double(refusals))) : tries == 1 ? 0.1 : min(8, 0.25 * pow(2, Double(tries))) * Double.random(in: 0.6...1.2), turn = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in if let self, self.turn == turn { self.dial() } }
    }

    /// The window has moved on: what's left is sent, and then the line is let go.
    func leave(_ done: @escaping () -> Void) {
        _ = mine()
        keep(leaving: true)
        left = raw
        store = nil
        gone = done
        told = nil
        flush()
        finish()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.end(); done() }
    }
    private func finish() {
        guard let gone, !ended, let t = together, let raw, !t.waiting(raw) else { return }
        // all of it is there: the file as it was left is what the next one to open it goes on from
        if let left { LiveKept.write(id, .init(together: Together(client: client, base: left, rev: t.rev, seq: t.seq), mine: left, names: codec.names, left: false, file: LiveKept.look(path))) }
        end()
        gone()
        CloudSync.shared.kick(after: 2)
    }
    func end() {
        ended = true
        turn += 1
        stream?.cancel()
        for t in [flushTimer, ticker, mouser, slow] { t?.invalidate() }
    }

    // MARK: the window's issue

    /// The issue as the window has it now, as it travels.
    private func mine() -> J? {
        guard let store, raw != nil else { return raw }
        if let seen, seen == store.issue { return raw }
        let (now, fresh) = codec.encode(store.issue)
        raw = Merge.apply(raw!, Merge.diff(shadow, now))
        shadow = now
        new = fresh
        seen = store.issue
        return raw
    }
    /// Makes the window's issue what it has come to with somebody else's change in it.
    private func put(_ to: J, writer: Int?) {
        defer { raw = to }
        guard let store, var now = codec.decode(to) else { return }
        let was = store.issue
        now.stage = was.stage
        shadow = codec.encode(now).0
        seen = now
        guard now != was else { return }
        store.heard(now, was: was, writer: writer)
        seen = store.issue
        if store.issue != now { soon() }
    }

    // MARK: what's heard

    private func take(_ m: J) {
        switch m["t"]?.string {
        case "gone": LiveIssue.shared.refuse(id); end()
        case "at": peer(m["n"]?.int) { $0.at = Peer.At(m["at"]) }
        case "point":
            guard store != nil, let n = m["n"]?.int else { return }
            LiveIssue.shared.spots[n] = m["point"].flatMap { p in p["page"]?.string.map { .init(page: $0.uppercased(), x: p["x"]?.number ?? 0, y: p["y"]?.number ?? 0) } }
        case "join": if let p = m["person"].flatMap(Peer.init), store != nil { LiveIssue.shared.peers.append(p); PeerFields.redraw() }
        case "leave": if store != nil { LiveIssue.shared.peers.removeAll { $0.id == m["n"]?.int }; m["n"]?.int.map { LiveIssue.shared.spots[$0] = nil }; PeerFields.redraw() }
        default: held.append(m); pump()
        }
    }
    private func peer(_ n: Int?, _ f: (inout Peer) -> Void) {
        guard store != nil, let i = LiveIssue.shared.peers.firstIndex(where: { $0.id == n }) else { return }
        f(&LiveIssue.shared.peers[i])
        PeerFields.redraw()
    }
    /// Nothing changes under a hand that's dragging something or a letter that's half typed: it waits until that's done.
    private var busy: Bool { guard let store else { return false }; return store.editingNow || store.inPlace != nil || store.pointer.isDragging || PeerFields.composing }

    private func pump() {
        guard !working, !held.isEmpty, !busy, !ended else { return }
        working = true
        Task { @MainActor in
            while !held.isEmpty, !busy, !ended { let m = held.removeFirst(); await now(m) }
            working = false
        }
    }
    @MainActor private func now(_ m: J) async {
        let turn = turn
        switch m["t"]?.string {
        case "hello":
            guard let doc = m["doc"], let rev = m["rev"]?.int else { return }
            if together == nil {
                let was = m["was"].flatMap { $0.object == nil ? nil : $0 } ?? doc
                if let store { codec.match(was, store.issue) }
                together = Together(client: client, base: was)
                raw = was
                if let i = codec.decode(was) { shadow = codec.encode(i).0 }
                seen = nil
            }
            let seq = m["seq"]?.int ?? 0
            if let l = leftSeq, let left, seq > l { together = Together(client: client, base: left, rev: rev, seq: seq) }
            leftSeq = nil
            await fetch(doc)
            guard turn == self.turn, let mine = mine() else { return }
            let to = together!.whole(rev, doc, last: seq, mine)
            tries = 0
            online = true
            told = nil
            pointed = .null
            if store != nil { LiveIssue.shared.spots = [:]; LiveIssue.shared.peers = (m["people"]?.list ?? []).compactMap(Peer.init) }
            put(to, writer: nil)
            savedAs = m["version"]?.int.map { ($0, m["signature"]?.string ?? "") }
            flush(); whereabouts(); say(); finish(); PeerFields.redraw()
        case "op":
            guard let rev = m["rev"]?.int else { return }
            let ops = m["mine"] == nil ? Step.list(m["ops"]) : nil, n = m["n"]?.int
            if let ops, let t = together {
                // a picture is here before anything names it
                await fetch(Merge.apply(t.base, ops))
                guard turn == self.turn else { return }
            }
            if ops == nil { refusals = 0 }
            guard let mine = mine() else { return }
            if let at = m["at"] { peer(n) { $0.at = Peer.At(at) } }
            guard let to = together?.heard(rev, ops, mine) else { again(); return }
            if ops != nil { put(to, writer: n) }
            flush(); say(); finish()
        case "saved":
            savedAs = m["version"]?.int.map { ($0, m["signature"]?.string ?? "") }
            if store != nil { CloudSync.shared.schedulePages(after: CloudSync.pagesDelay) }
        case "check":
            if let t = together, t.sent == nil, m["rev"]?.int == t.rev, let s = m["sum"]?.number, s != Double(Merge.sum(t.base)) { NSLog("Typeset: this copy had come to differ"); again() }
        default: break
        }
    }
    private func fetch(_ doc: J) async {
        let need = codec.missing(in: doc)
        guard !need.isEmpty else { return }
        let engine = CloudEngine(api: api, me: CloudUser(id: "", name: "", email: ""), piece: 8 << 20, ledger: CloudLedger(), server: [])
        for (sha, url) in need { try? await engine.download(sha, to: url) }          // one that can't be had shows as missing, as ever
    }

    // MARK: what's said

    func soon() {
        guard flushTimer == nil, !ended else { return }
        let t = Timer(timeInterval: 0.04, repeats: false) { [weak self] _ in self?.flushTimer = nil; self?.flush(); self?.say() }
        RunLoop.main.add(t, forMode: .common)
        flushTimer = t
    }
    private func flush() {
        guard online, !ended, !busy, held.isEmpty, together?.sent == nil, let mine = mine() else { return }
        if !new.isEmpty { upload(); return }
        guard let s = together?.next(mine) else { return }
        let at = place()
        told = at
        k += 1
        push(.obj(["seq": .num(Double(s.seq)), "rev": .num(Double(s.rev)), "ops": .arr(s.ops.map(\.json)), "at": at, "k": .num(Double(k))]), change: true)
    }
    /// Pictures go up before the change that names them.
    private func upload() {
        guard !uploading else { return }
        uploading = true
        let files = new, api = api, ledger = CloudSync.shared.ledger
        Task { @MainActor in
            defer { uploading = false }
            for p in files {
                let url = IssueStore.imageURL(for: p) ?? URL(fileURLWithPath: p)
                let part = await Task.detached(priority: .userInitiated) { () -> CloudManifest.Part? in
                    var e = CloudEngine(api: api, me: CloudUser(id: "", name: "", email: ""), piece: 8 << 20, ledger: ledger, server: [])
                    guard let part = e.part(for: url, name: url.lastPathComponent) else { return nil }
                    do { try await e.put(part.file, sha: part.sha, size: part.size); return part } catch { return .init(name: "", sha: "", file: url, size: 0) }
                }.value
                if let part, part.name.isEmpty { again(); return }                   // it couldn't be sent: the line is tried again, and this with it
                guard let part else { codec.pair(url.lastPathComponent, p); continue }  // the file isn't there: it goes by its name alone
                let own = String(part.sha.prefix(8)) + "-", name = part.name.hasPrefix(own) ? part.name : own + part.name
                codec.pair(name, p)
                raw = raw?.with("$media", (raw?["$media"] ?? .obj([:])).with(name, .str(part.sha)))
            }
            seen = nil
            new = []
            uploading = false
            flush()
        }
    }
    /// Where this person is: in which story, in which of its fields and how far along, or on which page with what chosen.
    private func place() -> J {
        guard let store, NSApp.isActive || told == nil else { return told ?? .null }
        let stage = store.issue.stage
        var o: [String: J] = ["step": .str(stage.rawValue)]
        if stage == .stories {
            o["story"] = store.selection.map { .str($0.uuidString) } ?? .null
            if let (p, r) = PeerFields.chosen { o["story"] = .str(p.story.uuidString); o["field"] = .str(p.field); o["index"] = .num(Double(r.location)); o["length"] = .num(Double(r.length)) }
        } else if stage == .pages {
            let i = store.selectionPage ?? store.focusedPage ?? 0
            o["page"] = store.issue.layout?.pages[safe: i].map { .str($0.id.uuidString) } ?? .null
            o["items"] = .arr(store.selectionSet.prefix(40).map { s in switch s { case .block(let id): .str("block:" + id.uuidString); case .inset(let id): .str("inset:" + id.uuidString); case .component(let id): .str("component:" + id.uuidString) } }.sorted { ($0.string ?? "") < ($1.string ?? "") })
        }
        return .obj(o)
    }
    func whereabouts() {
        guard online, !ended, store != nil else { return }
        let at = place()
        guard at != told else { return }
        told = at
        k += 1
        push(.obj(["at": at, "k": .num(Double(k))]), change: false)
    }
    /// Where the mouse is on a page, for the others: looked at twenty times a second, said only when it has moved, one at a time,
    /// so a slow line has fewer of them and never old ones.
    private var pointed = J.null, pointing = false
    private func mouse() {
        guard online, !ended, !pointing, let store, !LiveIssue.shared.peers.isEmpty else { return }
        guard store.issue.stage == .pages || pointed != .null || LivePages.put != nil else { return }
        point(LivePages.put ?? (store.issue.stage == .pages ? LivePages.mouse(store) : .null))
    }
    func point(_ p: J) {
        guard p != pointed, !pointing, online, !ended else { return }
        pointed = p
        pointing = true
        k += 1
        let body = J.obj(["point": p, "k": .num(Double(k))]).data(), api = api, route = "/together/push?\(query)"
        Task.detached(priority: .utility) { [weak self] in
            var r = api.request("POST", route)
            r.timeoutInterval = 2
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            _ = try? await CloudAPI.session.upload(for: r, from: body)
            await MainActor.run { self?.pointing = false }
        }
    }
    /// A mouse that hasn't moved for a while goes from the page.
    private func stillness() {
        guard store != nil, !LiveIssue.shared.spots.isEmpty else { return }
        let old = LiveIssue.shared.spots.filter { $0.value.at.timeIntervalSinceNow < -5 }
        for n in old.keys { LiveIssue.shared.spots[n] = nil }
    }
    private func push(_ m: J, change: Bool) {
        let turn = turn, api = api, route = "/together/push?\(query)"
        Task.detached(priority: .userInitiated) { [weak self] in
            let body = m.data()
            for n in 0..<3 {
                let status = (try? await api.send("POST", route, body: body))?.1 ?? 0
                if status == 200 || !change { return }
                if status == 409 { await MainActor.run { self?.refusals += 1 } }
                if status == 0 || status == 429 || status >= 500, n < 2 { try? await Task.sleep(for: .milliseconds(700)); continue }
                break
            }
            await MainActor.run { if let self, self.turn == turn { self.again() } }
        }
    }

    // MARK: what becomes of it

    /// What the sync box says. A change that's there and back at once isn't worth a flicker.
    private func say() {
        guard store != nil, !ended else { return }
        let live = LiveIssue.shared, waits = together?.sent != nil || !new.isEmpty || flushTimer != nil
        let now: LiveIssue.Phase = !online ? (together == nil && tries < 3 ? .saving : .local) : waits ? .saving : .complete
        slow?.invalidate()
        if now == .saving, live.phase == .complete {
            let t = Timer(timeInterval: 0.6, repeats: false) { [weak self] _ in
                guard let self, self.store != nil, !self.ended, self.online, self.together?.sent != nil || !self.new.isEmpty else { return }
                live.phase = .saving
            }
            RunLoop.main.add(t, forMode: .common)
            slow = t
        } else if live.phase != now { live.phase = now }
    }
    /// Written beside the working copy each time that is (`IssueStore.saveNow`) and at no other time: were this the newer of the
    /// two, what others had done in between would look, at the next launch, to have been taken out here.
    func keep(leaving: Bool = false) {
        guard store != nil, let t = together, let mine = mine() else { return }
        LiveKept.write(id, .init(together: t, mine: mine, names: codec.names, left: leaving, file: LiveKept.look(path)))
    }
}

/// The pages on the screen, to tell which of them the mouse is on and where.
enum LivePages {
    private static let all = NSHashTable<PageDropView>.weakObjects()
    static func add(_ v: PageDropView) { all.add(v) }
    /// Where the mouse is said to be when there's no window (LiveHeadless.swift).
    static var put: J?
    static func mouse(_ store: IssueStore) -> J {
        guard NSApp.isActive else { return .null }
        for v in all.allObjects {
            guard let w = v.window, w.isKeyWindow, !v.isHiddenOrHasHiddenAncestor else { continue }
            let at = v.convert(w.mouseLocationOutsideOfEventStream, from: nil)
            guard v.pageRect.contains(at), v.visibleRect.contains(at), let page = store.issue.layout?.pages[safe: v.index] else { continue }
            let p = v.pagePoint(at)
            return .obj(["page": .str(page.id.uuidString), "x": .num((p.x * 10).rounded() / 10), "y": .num((p.y * 10).rounded() / 10)])
        }
        return .null
    }
}
