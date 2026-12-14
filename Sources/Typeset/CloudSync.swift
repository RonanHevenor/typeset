import Foundation
import AppKit
import Observation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

// Cloud Sync: every `.typeset` file this Mac knows about is kept in step with the paper's sync server, both ways.
// It's on only when the paper's settings name a server (the Polytechnic build's do) and someone has signed in with
// their CMS account.
//
// A file belongs to whoever first sent it. Each file on this Mac has an identity kept here (not in the file), so a
// copy made in Finder, or a file handed over by someone else, is a version of its own under the same issue.
// What goes up is the file's parts, each named by its checksum: a picture twenty versions share is sent and kept
// once, and big parts go in pieces. Pictures are cut down to what newsprint (and a screen) can show on the way.

struct CloudUser: Codable, Equatable {
    var id: String
    var name: String
    var email: String
    var admin: Bool?
}

/// A version on the server, as its list describes it.
struct CloudFile: Codable, Identifiable, Hashable {
    struct Owner: Codable, Hashable { var id: String; var name: String }
    var id: String
    var name: String
    var volume: String
    var issue: String
    var date: String
    var rev: Int
    var owner: Owner
    var updated: Double
    var signature: String?
    var size: Int?
    var isPublic: Bool?
    var pages: Int?
    enum CodingKeys: String, CodingKey { case id, name, volume, issue, date, rev, owner, updated, signature, size, pages; case isPublic = "public" }
    var issueKey: String { volume.trimmed.uppercased() + "|" + issue.trimmed.uppercased() }
    var saved: Date { Date(timeIntervalSince1970: updated / 1000) }
    var title: String { name.replacingOccurrences(of: ".typeset", with: "") }
}

enum CloudState: Equatable {
    case off                    // no server named: nothing shows
    case complete
    case syncing
    case waiting(String)        // the server asked to wait, and why
    case problem(String)        // why nothing is syncing
}

/// What this Mac remembers about each file it syncs.
struct CloudLedger: Codable {
    struct Entry: Codable {
        var id: String
        var rev = 0
        var signature = ""
        var modified = 0.0
        var size = 0
        var forkedFrom: String?
        /// Somebody else's, which is edited here as well.
        var theirs: Bool?
        /// The checksum of each page's picture as last sent, and of the issue they were drawn from.
        var pageImages: [String]?
        var pagesDigest: String?
    }
    var files: [String: Entry] = [:]            // by path
    /// Files of mine that were deleted here: not to be fetched again.
    var gone: Set<String> = []
    /// A picture's checksum → the checksum of what's sent in its place ("" when it goes as it is).
    var renditions: [String: String] = [:]
}

struct CloudFailure: Error, Equatable {
    var reason: String
    var waiting = false
    static let signedOut = CloudFailure(reason: "Not signed in")
}

@Observable
final class CloudSync {
    static let shared = CloudSync()

    var state: CloudState = .off
    /// The open issue's own save, which comes before any syncing: changes not yet written, then being written.
    enum LocalSave { case none, unsaved, saving }
    var localSave: LocalSave = .none
    private(set) var user: CloudUser?
    private(set) var disk: (used: Int64, free: Int64, total: Int64)?
    /// Other people's versions on the server, for the issue manager.
    private(set) var others: [CloudFile] = []
    private(set) var signingIn = false
    var signInProblem: String?

    @ObservationIgnored var token: String?
    @ObservationIgnored var running = false
    @ObservationIgnored var again = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var pagesTimer: Timer?
    @ObservationIgnored weak var store: IssueStore?
    @ObservationIgnored var drawingSpare = false
    @ObservationIgnored var spareProcess: Process?
    @ObservationIgnored let work = DispatchQueue(label: "typeset.cloud", qos: .utility)
    @ObservationIgnored var ledger = CloudLedger()

    // MARK: where things are

    /// The server's address from the paper's settings ("https://poly.rpi.edu/typeset"), or nil when there's none.
    static var server: URL? {
        let named = ProcessInfo.processInfo.environment["TYPESET_SYNC_SERVER"] ?? Paper.settings.syncServer
        var s = named.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        return URL(string: s)
    }
    static var sessionURL: URL { IssueStore.supportDir.appendingPathComponent("cloud-session.json") }
    static var ledgerURL: URL { IssueStore.supportDir.appendingPathComponent("cloud-files.json") }
    static var cacheDir: URL { IssueStore.supportDir.appendingPathComponent("CloudCache", isDirectory: true) }
    /// Where versions that come down from the server are put.
    static var folder: URL {
        if let test = ProcessInfo.processInfo.environment["TYPESET_CLOUD_DIR"] { return URL(fileURLWithPath: test, isDirectory: true) }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Typeset", isDirectory: true)
    }
    static var device: String { ProcessInfo.processInfo.environment["TYPESET_DEVICE"] ?? Host.current().localizedName ?? "Mac" }

    private struct Session: Codable { var server: String; var token: String; var user: CloudUser }

    private init() {
        if let d = try? Data(contentsOf: Self.ledgerURL), let l = try? JSONDecoder().decode(CloudLedger.self, from: d) { ledger = l }
        if let d = try? Data(contentsOf: Self.sessionURL), let s = try? JSONDecoder().decode(Session.self, from: d),
           s.server == Self.server?.absoluteString {
            token = s.token
            user = s.user
        }
        state = Self.server == nil ? .off : token == nil ? .problem("Not signed in") : .syncing
    }

    func saveLedger() {
        if let d = try? JSONEncoder().encode(ledger) { try? d.write(to: Self.ledgerURL, options: .atomic) }
    }

    // MARK: starting and stopping

    /// Called once the app is up, and whenever the settings change.
    func begin(store: IssueStore? = nil) {
        if let store { self.store = store }
        timer?.invalidate()
        guard Self.server != nil else { state = .off; return }
        if token == nil { state = .problem("Not signed in"); return }
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.kick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        kick()
    }

    /// The server in the settings was changed: a session for another server is no use here.
    func serverChanged() {
        let saved = (try? Data(contentsOf: Self.sessionURL)).flatMap { try? JSONDecoder().decode(Session.self, from: $0) }
        if token != nil, saved?.server != Self.server?.absoluteString { forgetSession() }
        begin()
    }

    /// Asks for a pass soon. Passes never overlap: one asked for during another runs right after it.
    func kick(after delay: TimeInterval = 0.3) {
        guard Self.server != nil, token != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if self.running { self.again = true; return }
            self.running = true
            Task { await self.pass() }
        }
    }

    /// The open issue went to its file: it goes up now, and its pages a while after the editing stops.
    func noteSaved() {
        kick(after: 1)
        schedulePages(after: Self.pagesDelay)
    }

    static var pagesDelay: TimeInterval { ProcessInfo.processInfo.environment["TYPESET_PAGES_DELAY"].flatMap(Double.init) ?? 45 }

    func schedulePages(after delay: TimeInterval) {
        guard Self.server != nil, token != nil else { return }
        pagesTimer?.invalidate()
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in Task { await self?.sendPages() } }
        RunLoop.main.add(t, forMode: .common)
        pagesTimer = t
    }

    // MARK: signing in

    func signIn(email: String, password: String) {
        guard let server = Self.server, !signingIn else { return }
        signingIn = true
        signInProblem = nil
        Task { @MainActor in
            defer { signingIn = false }
            do {
                struct Reply: Decodable { var token: String; var user: CloudUser }
                let body = try JSONSerialization.data(withJSONObject: ["email": email, "password": password, "device": Self.device])
                let (data, status) = try await CloudAPI(server: server, token: nil).send("POST", "/login", body: body)
                guard status == 200, let r = try? JSONDecoder().decode(Reply.self, from: data) else {
                    signInProblem = CloudAPI.message(in: data) ?? "Couldn’t sign in."
                    return
                }
                token = r.token
                user = r.user
                Self.saveSession(server: server, token: r.token, user: r.user)
                state = .syncing
                begin()
            } catch {
                signInProblem = CloudAPI.failure(error).reason
            }
        }
    }

    /// Keeps the session (not the password) for the next launch, readable only by this user.
    static func saveSession(server: URL, token: String, user: CloudUser) {
        let s = Session(server: server.absoluteString, token: token, user: user)
        try? JSONEncoder().encode(s).write(to: sessionURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sessionURL.path)
    }

    func signOut() {
        if let server = Self.server, let token {
            Task { _ = try? await CloudAPI(server: server, token: token).send("POST", "/logout") }
        }
        forgetSession()
    }

    private func forgetSession() {
        token = nil
        user = nil
        LiveIssue.shared.leave()
        others = []
        disk = nil
        try? FileManager.default.removeItem(at: Self.sessionURL)
        timer?.invalidate()
        state = Self.server == nil ? .off : .problem("Not signed in")
    }

    /// For `--cloud --spare`: one round of spare-time drawing as the account just signed in.
    @MainActor
    func spareOnce(token: String, user: CloudUser) async {
        self.token = token
        self.user = user
        state = .complete
        await drawSpare()
    }

    // MARK: a pass

    @MainActor
    private func pass() async {
        defer {
            running = false
            LiveIssue.shared.check()
            if again { again = false; kick(after: 0.5) }
        }
        guard let server = Self.server, let token, let me = user else { return }
        let api = CloudAPI(server: server, token: token)
        do {
            struct Status: Decodable {
                struct Disk: Decodable { var total: Int64; var free: Int64; var used: Int64 }
                var busy: String?; var disk: Disk?; var piece: Int
            }
            struct Listing: Decodable { var files: [CloudFile]; var user: CloudUser? }
            let status: Status = try await api.get("/status")
            disk = status.disk.map { ($0.used, $0.free, $0.total) }
            let listing: Listing = try await api.get("/files")
            guard listing.user != nil else { throw CloudFailure.signedOut }
            if let busy = status.busy {
                others = listing.files.filter { $0.owner.id != me.id }
                throw CloudFailure(reason: busy, waiting: !busy.lowercased().contains("disk"))
            }

            let paths = await IssueShelf.shared.everyPath()
            let open = store?.fileURL?.standardizedFileURL.path
            let live = LiveIssue.shared.line?.path ?? (LiveIssue.shared.takes(open) ? open : nil)
            let engine = CloudEngine(api: api, me: me, piece: max(256 * 1024, min(status.piece, 32 << 20)), ledger: ledger, server: listing.files)
            let busyNow: () -> Void = { [weak self] in DispatchQueue.main.async { if self?.state != .syncing { self?.state = .syncing } } }
            let outcome = try await Task.detached(priority: .utility) { [engine] in
                var e = engine
                e.live = live
                return try await e.run(paths: paths, started: busyNow)
            }.value
            ledger = outcome.ledger
            saveLedger()
            let joined = Set(ledger.files.values.map(\.id))
            others = listing.files.filter { f in f.owner.id != me.id && !joined.contains(f.id) }
            if !outcome.written.isEmpty {
                IssueShelf.shared.refresh(also: store?.fileURL)
                // the open issue came down newer: show it, unless there's work here that hasn't been saved
                if let open, outcome.written.contains(open), let store, !store.isEdited {
                    try? store.open(URL(fileURLWithPath: open), staying: true)
                }
            }
            if let failure = outcome.failure { throw failure }
            state = .complete
            Task { await self.drawSpare() }                     // pages for versions that have none, if this Mac is idle
            if outcome.sent, pagesTimer?.isValid != true { schedulePages(after: 3) }
            else if let open, ledger.files[open].map({ $0.rev > 0 && $0.pageImages == nil }) == true, pagesTimer?.isValid != true { schedulePages(after: 3) }
        } catch {
            let f = CloudAPI.failure(error)
            if f == .signedOut { forgetSession() }
            else { state = f.waiting ? .waiting(f.reason) : .problem(f.reason) }
            if f.waiting { kick(after: 20) }
        }
    }

    // MARK: someone else's version

    /// Brings another person's version to this Mac, to be worked on together, and gives back where it went.
    @MainActor
    func join(_ file: CloudFile) async throws -> URL {
        guard let server = Self.server, let token, let me = user else { throw CloudFailure.signedOut }
        var engine = CloudEngine(api: CloudAPI(server: server, token: token), me: me, piece: 8 << 20, ledger: ledger, server: [])
        state = .syncing
        let url = try await engine.fetch(file, to: nil)
        var e = CloudLedger.Entry(id: file.id, rev: engine.fetched.rev, signature: engine.fetched.signature)
        e.theirs = true
        if let s = CloudEngine.stat(url.path) { e.modified = s.modified; e.size = s.size }
        LiveKept.drop(file.id)
        ledger = engine.ledger
        ledger.files[url.standardizedFileURL.path] = e
        saveLedger()
        KnownFiles.note(url)
        IssueShelf.shared.refresh(also: url)
        kick()
        return url
    }
}

// MARK: - the files this Mac has saved

/// Everywhere an issue has been saved or opened from, so files outside Downloads and Documents are found again
/// without searching the disk.
enum KnownFiles {
    private static let key = "KnownIssueFiles"
    private static var fileURL: URL { IssueStore.supportDir.appendingPathComponent("known-files.json") }

    static var all: [String] {
        (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    static func note(_ url: URL) {
        guard url.pathExtension.lowercased() == IssueFile.fileExtension else { return }
        let path = url.standardizedFileURL.path
        var list = all
        guard !list.contains(path) else { return }
        list.append(path)
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: fileURL, options: .atomic) }
    }

    static func forget(_ paths: [String]) {
        let list = all.filter { !paths.contains($0) }
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: fileURL, options: .atomic) }
    }
}

// MARK: - talking to the server

struct CloudAPI {
    var server: URL
    var token: String?

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 3600
        c.waitsForConnectivity = false
        c.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: c)
    }()

    func request(_ method: String, _ route: String) -> URLRequest {
        var r = URLRequest(url: URL(string: server.absoluteString + "/api" + route)!)
        r.httpMethod = method
        if let token { r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return r
    }

    func send(_ method: String, _ route: String, body: Data? = nil, json: Bool = true) async throws -> (Data, Int) {
        var r = request(method, route)
        if body != nil, json { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response): (Data, URLResponse)
        if let body { (data, response) = try await CloudAPI.session.upload(for: r, from: body) }
        else { (data, response) = try await CloudAPI.session.data(for: r) }
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func get<T: Decodable>(_ route: String) async throws -> T {
        let (data, status) = try await send("GET", route)
        try Self.check(status, data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func message(in data: Data) -> String? {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String
    }

    /// Turns an answer that isn't a yes into the reason for it.
    static func check(_ status: Int, _ data: Data) throws {
        if (200..<300).contains(status) { return }
        if status == 401 { throw CloudFailure.signedOut }
        if status == 503, let why = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["busy"] as? String {
            throw CloudFailure(reason: why, waiting: !why.lowercased().contains("disk"))
        }
        if status == 502 || status == 503 || status == 504 { throw CloudFailure(reason: "Server not answering") }
        throw CloudFailure(reason: message(in: data) ?? "Server error \(status)")
    }

    static func failure(_ error: Error) -> CloudFailure {
        if let f = error as? CloudFailure { return f }
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
                return CloudFailure(reason: "Offline")
            default: return CloudFailure(reason: "Server not answering")
            }
        }
        if error is DecodingError { return CloudFailure(reason: "Server not answering") }
        return CloudFailure(reason: error.localizedDescription)
    }
}

// MARK: - the work of a pass

/// One file taken apart: its `issue.json` and its pictures, each with the checksum of what would be sent.
struct CloudManifest {
    struct Part { var name: String; var sha: String; var file: URL; var size: Int }
    var dir: URL
    var issue: Part
    var media: [Part]
    var volume = "", edition = "", date = "", stories = 0
    var signature: String {
        let lines = [issue.sha] + media.map { "\($0.name):\($0.sha)" }.sorted()
        return CloudEngine.sha(Data(lines.joined(separator: "\n").utf8))
    }
}

struct CloudEngine {
    struct Outcome { var ledger: CloudLedger; var written: Set<String> = []; var sent = false; var failure: CloudFailure? }

    var api: CloudAPI
    var me: CloudUser
    var piece: Int
    var ledger: CloudLedger
    var server: [CloudFile]
    /// The file that's open with its changes going as they're made (LiveIssue.swift): not a pass's to send or bring down.
    var live: String?
    /// What the last `fetch` brought.
    var fetched = (rev: 0, signature: "")

    static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func sha(of url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func stat(_ path: String) -> (modified: Double, size: Int)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path), let d = a[.modificationDate] as? Date else { return nil }
        return (d.timeIntervalSince1970, (a[.size] as? NSNumber)?.intValue ?? 0)
    }

    private static func tool(_ path: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    private static func scratch() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("typeset-cloud-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    // MARK: pictures

    /// What's sent in place of a picture: a JPEG or PNG bigger than print needs is cut to 2400 pixels on its long
    /// side (240 to the inch across a full page), and a heavy JPEG is saved again a little lighter. Anything else,
    /// and anything already small, goes as it is. Doing it to its own result changes nothing.
    static func rendition(of url: URL) -> Data? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(src) as String?,
              type == UTType.jpeg.identifier || type == UTType.png.identifier,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0,
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int else { return nil }
        let long = max(w, h), jpeg = type == UTType.jpeg.identifier
        let heavy = jpeg && Double(size) / Double(w * h) > 1.0
        guard long > 2400 || heavy else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(long, 2400), kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, (jpeg ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, (jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.8] : [:]) as CFDictionary)
        guard CGImageDestinationFinalize(dest), out.length < size * 9 / 10 else { return nil }
        return out as Data
    }

    /// The part to send for a picture: itself, or its lighter rendition (made once and kept by checksum).
    mutating func part(for file: URL, name: String) -> CloudManifest.Part? {
        guard let own = Self.sha(of: file) else { return nil }
        let fm = FileManager.default
        let size = { (u: URL) in ((try? fm.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.intValue ?? 0 }
        if let known = ledger.renditions[own] {
            if known.isEmpty { return .init(name: name, sha: own, file: file, size: size(file)) }
            let kept = CloudSync.cacheDir.appendingPathComponent(known)
            if fm.fileExists(atPath: kept.path) { return .init(name: name, sha: known, file: kept, size: size(kept)) }
        }
        guard let lighter = Self.rendition(of: file) else {
            ledger.renditions[own] = ""
            return .init(name: name, sha: own, file: file, size: size(file))
        }
        let sha = Self.sha(lighter)
        try? fm.createDirectory(at: CloudSync.cacheDir, withIntermediateDirectories: true)
        let kept = CloudSync.cacheDir.appendingPathComponent(sha)
        try? lighter.write(to: kept, options: .atomic)
        ledger.renditions[own] = sha
        ledger.renditions[sha] = ""
        return .init(name: name, sha: sha, file: kept, size: lighter.count)
    }

    /// Takes a `.typeset` file apart. The caller removes `dir` when it's done with the parts.
    mutating func manifest(of path: String) -> CloudManifest? {
        let dir = Self.scratch()
        guard Self.tool("/usr/bin/ditto", ["-x", "-k", path, dir.path]) else { try? FileManager.default.removeItem(at: dir); return nil }
        let issueURL = dir.appendingPathComponent("issue.json")
        guard let data = try? Data(contentsOf: issueURL) else { try? FileManager.default.removeItem(at: dir); return nil }
        var parts: [CloudManifest.Part] = []
        let mediaDir = dir.appendingPathComponent("Media")
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: mediaDir.path)) ?? []).sorted() where !name.hasPrefix(".") {
            if let p = part(for: mediaDir.appendingPathComponent(name), name: name) { parts.append(p) }
        }
        var m = CloudManifest(dir: dir, issue: .init(name: "issue.json", sha: Self.sha(data), file: issueURL, size: data.count), media: parts)
        struct Head: Decodable {
            struct Nothing: Decodable {}
            var volume: String?, edition: String?, date: Date?, articles: [Nothing]?
        }
        if let head = try? IssueStore.decoder().decode(Head.self, from: data) {
            m.volume = head.volume ?? ""
            m.edition = head.edition ?? ""
            m.stories = head.articles?.count ?? 0
            if let d = head.date { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); m.date = f.string(from: d) }
        }
        return m
    }

    // MARK: sending

    /// Sends one blob, in pieces, picking up where an earlier try left off.
    func put(_ file: URL, sha: String, size: Int) async throws {
        guard let handle = try? FileHandle(forReadingFrom: file) else { throw CloudFailure(reason: "Couldn’t read a file") }
        defer { try? handle.close() }
        var offset = 0
        var tries = 0
        repeat {
            try handle.seek(toOffset: UInt64(offset))
            let chunk = (try handle.read(upToCount: piece)) ?? Data()
            var r = api.request("PUT", "/blobs/\(sha)?offset=\(offset)&total=\(size)")
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let (data, response) = try await CloudAPI.session.upload(for: r, from: chunk)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if status == 409, let have = reply?["received"] as? Int, tries < 4 { offset = have; tries += 1; continue }
            try CloudAPI.check(status, data)
            if reply?["done"] as? Bool == true { return }
            offset = (reply?["received"] as? Int) ?? (offset + chunk.count)
        } while offset < size
    }

    /// Sends `m` as the next revision of the file with this id. Gives back the revision it became.
    func commit(_ m: CloudManifest, id: String, name: String, baseRev: Int, forkedFrom: String?) async throws -> (rev: Int?, conflict: String?) {
        var body: [String: Any] = [
            "name": name, "volume": m.volume, "number": m.edition, "date": m.date, "stories": m.stories,
            "signature": m.signature, "issue": m.issue.sha, "baseRev": baseRev, "device": CloudSync.device,
            "media": m.media.map { ["name": $0.name, "sha": $0.sha] },
        ]
        if let forkedFrom { body["forkedFrom"] = forkedFrom }
        let payload = try JSONSerialization.data(withJSONObject: body)
        for _ in 0..<3 {
            let (data, status) = try await api.send("POST", "/files/\(id)/revisions", body: payload)
            let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if status == 409 { return (nil, reply?["error"] as? String ?? "behind") }
            try CloudAPI.check(status, data)
            if let rev = reply?["rev"] as? Int { return (rev, nil) }
            guard let missing = reply?["missing"] as? [String] else { break }
            let parts = Dictionary(([m.issue] + m.media).map { ($0.sha, $0) }, uniquingKeysWith: { a, _ in a })
            for sha in missing { if let p = parts[sha] { try await put(p.file, sha: sha, size: p.size) } }
        }
        throw CloudFailure(reason: "Server not answering")
    }

    // MARK: fetching

    func download(_ sha: String, to url: URL) async throws {
        let (tmp, response) = try await CloudAPI.session.download(for: api.request("GET", "/blobs/\(sha)"))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 { try CloudAPI.check(status, (try? Data(contentsOf: tmp)) ?? Data()) }
        guard Self.sha(of: tmp) == sha else { throw CloudFailure(reason: "A file arrived damaged") }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: tmp, to: url)
    }

    /// Writes the server's latest revision of `file` to `path` (or, with no path, to a new file in the sync
    /// folder called `named`). Pictures the file at `path` already holds aren't fetched again.
    mutating func fetch(_ file: CloudFile, to path: String?, named: String? = nil) async throws -> URL {
        struct Manifest: Decodable {
            struct Part: Decodable { var name: String?; var sha: String }
            var rev: Int; var signature: String; var issue: Part; var media: [Part]
        }
        let fm = FileManager.default
        let man: Manifest = try await api.get("/files/\(file.id)/manifest")
        fetched = (man.rev, man.signature)
        let dir = Self.scratch(), mediaDir = dir.appendingPathComponent("Media", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)

        var have: [String: URL] = [:]                   // checksum → a copy already on this Mac
        var old: URL?
        if let path, fm.fileExists(atPath: path), let m = manifest(of: path) {
            old = m.dir
            for p in m.media { have[p.sha] = p.file }
        }
        defer { if let old { try? fm.removeItem(at: old) } }

        try await download(man.issue.sha, to: dir.appendingPathComponent("issue.json"))
        for p in man.media {
            guard let name = p.name, !name.contains("/") else { continue }
            let dest = mediaDir.appendingPathComponent(name)
            if let local = have[p.sha] { try fm.copyItem(at: local, to: dest) } else { try await download(p.sha, to: dest) }
            ledger.renditions[p.sha] = ""
        }

        let url: URL
        if let path { url = URL(fileURLWithPath: path) } else {
            try fm.createDirectory(at: CloudSync.folder, withIntermediateDirectories: true)
            let base = (named ?? file.title).replacingOccurrences(of: "/", with: "-")
            var candidate = CloudSync.folder.appendingPathComponent(base + ".typeset"), n = 2
            while fm.fileExists(atPath: candidate.path) { candidate = CloudSync.folder.appendingPathComponent("\(base) \(n).typeset"); n += 1 }
            url = candidate
        }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent)-\(UUID().uuidString.prefix(6)).zip")
        guard Self.tool("/usr/bin/ditto", ["-c", "-k", "--norsrc", dir.path, tmp.path]) else { throw CloudFailure(reason: "Couldn’t write a file") }
        try? fm.removeItem(at: url)
        try fm.moveItem(at: tmp, to: url)
        if path != nil, let s = Self.stat(url.path) {
            var e = ledger.files[url.path] ?? .init(id: file.id)
            e.id = file.id; e.rev = man.rev; e.signature = man.signature; e.modified = s.modified; e.size = s.size
            e.pageImages = nil; e.pagesDigest = nil
            ledger.files[url.path] = e
        }
        return url
    }

    // MARK: the pass itself

    mutating func run(paths: [String], started: () -> Void) async throws -> Outcome {
        let fm = FileManager.default
        var out = Outcome(ledger: ledger)
        let serverByID = Dictionary(server.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let present = Set(paths.filter { fm.fileExists(atPath: $0) })

        // files that moved keep who they are; files that are gone aren't fetched back
        var orphans = ledger.files.filter { !present.contains($0.key) && !fm.fileExists(atPath: $0.key) }
        for path in present.sorted() where ledger.files[path] == nil {
            guard let s = Self.stat(path) else { continue }
            if let from = orphans.first(where: { $0.value.size == s.size && abs($0.value.modified - s.modified) < 1 }) {
                ledger.files[path] = from.value
                ledger.files[from.key] = nil
                orphans[from.key] = nil
            }
        }
        for (path, e) in orphans {
            ledger.files[path] = nil
            if e.rev > 0 { ledger.gone.insert(e.id) }
        }

        for path in present.sorted() {
            guard let s = Self.stat(path) else { continue }
            var e = ledger.files[path] ?? .init(id: UUID().uuidString)
            let onServer = serverByID[e.id]
            if path == live {
                // it's open, and its changes go as they're made
                e.size = s.size; e.modified = s.modified
                ledger.files[path] = e
                continue
            }
            if e.rev > 0, LiveKept.exists(e.id) {
                // it was: what's in the file is there too, unless some of it hasn't been sent, which goes when it's next opened
                if LiveKept.waits(e.id) { continue }
                if LiveKept.read(e.id)?.file != LiveKept.look(path) { LiveKept.drop(e.id) } else {
                e.size = s.size; e.modified = s.modified
                ledger.files[path] = e
                if let onServer, onServer.rev > e.rev {
                    started()
                    do { _ = try await fetch(onServer, to: path); LiveKept.drop(e.id); out.written.insert(path) } catch { out.failure = CloudAPI.failure(error) }
                }
                continue
                }
            }
            let touched = e.size != s.size || abs(e.modified - s.modified) > 0.001
            if !touched, e.rev > 0, (onServer?.rev ?? 0) <= e.rev { continue }                       // in step

            do {
                if !touched, let onServer, onServer.rev > e.rev {
                    // newer on the server, nothing new here: bring it down
                    started()
                    ledger.files[path] = e
                    _ = try await fetch(onServer, to: path)
                    out.written.insert(path)
                    continue
                }
                guard let m = manifest(of: path) else { continue }
                defer { try? fm.removeItem(at: m.dir) }
                let signature = m.signature
                if e.rev > 0, signature == e.signature, (onServer?.rev ?? 0) <= e.rev {
                    e.modified = s.modified; e.size = s.size                                     // saved again, nothing different
                    ledger.files[path] = e
                    continue
                }
                if let onServer, onServer.rev > e.rev {
                    if onServer.signature == signature { e.rev = onServer.rev }                    // the same edit, already there
                    else if signature == e.signature {
                        started()
                        ledger.files[path] = e
                        _ = try await fetch(onServer, to: path)
                        out.written.insert(path)
                        continue
                    } else {
                        // changed here and there: this one becomes a version of its own, and the other comes down beside it
                        e = .init(id: UUID().uuidString, forkedFrom: e.id)
                    }
                }
                if e.rev == 0 || signature != e.signature {
                    started()
                    let name = URL(fileURLWithPath: path).lastPathComponent
                    var result = try await commit(m, id: e.id, name: name, baseRev: e.rev, forkedFrom: e.forkedFrom)
                    if result.conflict == "owner" {
                        // it's someone else's: mine is a copy, a version of its own
                        e = .init(id: UUID().uuidString, forkedFrom: e.id)
                        result = try await commit(m, id: e.id, name: name, baseRev: 0, forkedFrom: e.forkedFrom)
                    }
                    guard let rev = result.rev else { ledger.files[path] = e; continue }      // behind: the next pass sorts it out
                    e.rev = rev
                    e.pagesDigest = nil
                    out.sent = true
                }
                e.signature = signature; e.modified = s.modified; e.size = s.size
                ledger.files[path] = e
            } catch {
                let f = CloudAPI.failure(error)
                out.failure = f
                if f == .signedOut || f.waiting || f.reason == "Offline" || f.reason == "Server not answering" { break }
            }
        }

        // my own versions that aren't on this Mac (made on another) come down into the sync folder
        if out.failure == nil {
            let here = Set(ledger.files.values.map(\.id))
            for f in server where f.owner.id == me.id && !here.contains(f.id) && !ledger.gone.contains(f.id) {
                do {
                    started()
                    let url = try await fetch(f, to: nil)
                    if let s = Self.stat(url.path) {
                        ledger.files[url.standardizedFileURL.path] = .init(id: f.id, rev: fetched.rev, signature: fetched.signature, modified: s.modified, size: s.size)
                    }
                    KnownFiles.note(url)
                    out.written.insert(url.standardizedFileURL.path)
                } catch { out.failure = CloudAPI.failure(error); break }
            }
        }
        out.ledger = ledger
        return out
    }
}
