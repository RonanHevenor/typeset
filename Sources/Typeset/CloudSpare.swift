import Foundation
import AppKit
import IOKit.ps
import CoreGraphics

// Pages drawn with time to spare. A version on the server whose pages are older than the version itself (nobody
// had it open long enough, or it came from a Mac that has since gone to sleep) is drawn by a Mac that has Typeset
// open and isn't doing much: the Mac the version came from first, any other after a while. The server hands each
// one to a single Mac at a time.
//
// The drawing runs in a process of its own (`Typeset --draw-pages`), so the window never waits on it, and it's
// held at the system's background priority whenever someone is at the Mac: it then gets only what nothing else
// wants. With nobody there and the processor free it runs at full speed. It doesn't run at all on battery, in Low
// Power Mode, when the Mac is hot or short of memory, or while the rest of the Mac is using half the processor.

/// How busy this Mac is, as far as drawing someone's pages in the background goes.
enum Spare {
    /// Seconds since anyone touched the keyboard, mouse or trackpad.
    static var untouched: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    static var onMains: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let kind = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return true }
        return kind == kIOPMACPowerKey
    }

    nonisolated(unsafe) private static var pressed = false
    nonisolated(unsafe) private static var pressure: DispatchSourceMemoryPressure?
    /// Starts listening for the system running short of memory.
    static func watchMemory() {
        guard pressure == nil else { return }
        let s = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        s.setEventHandler { pressed = !s.data.intersection([.warning, .critical]).isEmpty }
        s.resume()
        pressure = s
    }

    /// Why nothing should be drawn at all just now, or nil.
    static var stop: String? {
        if ProcessInfo.processInfo.environment["TYPESET_SPARE"] == "always" { return nil }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return "low power" }
        if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { return "hot" }
        if !onMains { return "battery" }
        if pressed { return "memory" }
        return nil
    }

    /// Processor time used so far: by everything on this Mac (summed over its cores), and by one process.
    struct Reading {
        var at = Date()
        var all = 0.0
        var one = 0.0
    }

    static func reading(of pid: pid_t? = nil) -> Reading {
        var r = Reading()
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        if ok == KERN_SUCCESS {
            // user, system and nice, in hundredths of a second
            r.all = (Double(info.cpu_ticks.0) + Double(info.cpu_ticks.1) + Double(info.cpu_ticks.3)) / 100
        }
        if let pid {
            var u = rusage_info_v2()
            let got = withUnsafeMutablePointer(to: &u) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            if got == 0 {
                var tb = mach_timebase_info_data_t()
                mach_timebase_info(&tb)
                r.one = Double(u.ri_user_time + u.ri_system_time) * Double(tb.numer) / Double(tb.denom) / 1e9
            }
        }
        return r
    }

    /// The share of the whole processor that everything but the one process used between two readings.
    static func others(from a: Reading, to b: Reading) -> Double {
        let dt = b.at.timeIntervalSince(a.at)
        guard dt > 0.2 else { return 0 }
        let used = max(0, (b.all - a.all) - max(0, b.one - a.one))
        return min(1, used / (dt * Double(ProcessInfo.processInfo.activeProcessorCount)))
    }

    /// Holds a process at the system's background priority (it runs only when nothing else wants to), or lets it go.
    static func hold(_ pid: pid_t, back: Bool) {
        setpriority(PRIO_DARWIN_PROCESS, id_t(pid), back ? PRIO_DARWIN_BG : 0)
    }
}

extension CloudSync {
    private static var deviceQuery: String {
        "?device=" + (device.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "Mac")
    }

    /// Draws pages for versions that have none, while this Mac has time to spare. One at a time; stops as soon as
    /// the Mac is wanted for something else.
    @MainActor
    func drawSpare() async {
        guard !drawingSpare, case .complete = state, let server = Self.server, let token, let me = user else { return }
        Spare.watchMemory()
        guard Spare.stop == nil else { return }
        drawingSpare = true
        defer { drawingSpare = false }

        let api = CloudAPI(server: server, token: token)
        let always = ProcessInfo.processInfo.environment["TYPESET_SPARE"] == "always"
        var skipped: Set<String> = []
        for _ in 0..<12 {
            // is the rest of the Mac quiet?
            let a = Spare.reading()
            try? await Task.sleep(for: .seconds(2))
            guard Spare.stop == nil, always || Spare.others(from: a, to: Spare.reading()) < 0.5 else { return }
            guard case .complete = state, self.token == token else { return }

            struct Work: Decodable { var files: [CloudFile] }
            guard let work: Work = try? await api.get("/work" + Self.deviceQuery) else { return }
            let open = store?.fileURL?.standardizedFileURL.path
            let openID = open.flatMap { ledger.files[$0]?.id }
            // the open issue sends its own pages
            guard let file = work.files.first(where: { !skipped.contains($0.id) && !($0.id == openID && store?.issue.layout != nil) }) else { return }
            skipped.insert(file.id)
            guard await claim(file, api: api) else { continue }

            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("typeset-spare-" + UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            var failed = false, sent = false
            do {
                // this Mac's own copy if it's the very revision; otherwise the server's
                var source = ledger.files.first { path, e in
                    guard e.id == file.id, e.rev == file.rev, let at = try? FileManager.default.attributesOfItem(atPath: path) else { return false }
                    return abs(((at[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) - e.modified) < 1 && (at[.size] as? NSNumber)?.intValue == e.size
                }.map { URL(fileURLWithPath: $0.key) }
                let mine = source
                if source == nil {
                    let (tmp, response) = try await CloudAPI.session.download(for: api.request("GET", "/files/\(file.id)/download?rev=\(file.rev)"))
                    try CloudAPI.check((response as? HTTPURLResponse)?.statusCode ?? 0, Data())
                    let to = dir.appendingPathComponent("issue.typeset")
                    try FileManager.default.moveItem(at: tmp, to: to)
                    source = to
                }
                let out = dir.appendingPathComponent("out", isDirectory: true)
                switch await draw(source!, into: out, renew: { [weak self] in await self?.claim(file, api: api) ?? false }) {
                case .stopped: break
                case .failed: failed = true
                case .drawn:
                    let images = try await sendDrawn(out, of: file, api: api, me: me)
                    sent = true
                    if let path = mine?.path, var e = ledger.files[path], e.rev == file.rev {
                        e.pageImages = images
                        ledger.files[path] = e
                        saveLedger()
                    }
                }
            } catch {
                // the network's trouble, not the file's
            }
            if !sent {
                let body = try? JSONSerialization.data(withJSONObject: ["release": true, "failed": failed])
                _ = try? await api.send("POST", "/files/\(file.id)/claim" + Self.deviceQuery, body: body)
                if !failed { return }                       // stopped for the Mac's sake: try again another time
            }
        }
    }

    private func claim(_ file: CloudFile, api: CloudAPI) async -> Bool {
        guard let body = try? JSONSerialization.data(withJSONObject: ["rev": file.rev]),
              let (_, status) = try? await api.send("POST", "/files/\(file.id)/claim" + Self.deviceQuery, body: body) else { return false }
        return status == 200
    }

    private enum Drawn { case drawn, stopped, failed }

    /// Runs the drawing in a process of its own and minds it: held back while someone's at the Mac or the Mac is
    /// busy, let go when it's idle, ended if the Mac shouldn't be drawing at all.
    @MainActor
    private func draw(_ source: URL, into out: URL, renew: @escaping () async -> Bool) async -> Drawn {
        guard let exe = Bundle.main.executableURL else { return .failed }
        let p = Process()
        p.executableURL = exe
        p.arguments = ["--draw-pages", source.path, "--out", out.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.qualityOfService = .utility
        let ended = AsyncStream<Void>.makeStream()
        p.terminationHandler = { _ in ended.continuation.yield(); ended.continuation.finish() }
        guard (try? p.run()) != nil else { return .failed }
        let pid = p.processIdentifier
        Spare.hold(pid, back: true)
        spareProcess = p
        defer { spareProcess = nil }
        let quitting = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in p.terminate() }
        defer { NotificationCenter.default.removeObserver(quitting) }

        let always = ProcessInfo.processInfo.environment["TYPESET_SPARE"] == "always"
        var stopped = false
        let minder = Task { @MainActor in
            let began = Date()
            var last = Spare.reading(of: pid), renewed = Date(), back = true
            while !Task.isCancelled, p.isRunning {
                try? await Task.sleep(for: .seconds(3))
                guard p.isRunning else { break }
                let now = Spare.reading(of: pid)
                let others = Spare.others(from: last, to: now)
                last = now
                if Spare.stop != nil || self.token == nil || Date().timeIntervalSince(began) > 1200 {
                    stopped = true
                    p.terminate()
                    break
                }
                // full speed only with nobody at the Mac and the processor otherwise free
                let free = always || (Spare.untouched > 60 && others < 0.5)
                if free == back { back = !free; Spare.hold(pid, back: back) }
                if Date().timeIntervalSince(renewed) > 240 {
                    renewed = Date()
                    if await !renew() { stopped = true; p.terminate(); break }
                }
            }
        }
        for await _ in ended.stream {}
        minder.cancel()
        if stopped { return .stopped }
        return p.terminationReason == .exit && p.terminationStatus == 0 ? .drawn : .failed
    }

    /// Sends what `--draw-pages` left in `dir` as the pages of `file`. Gives back each page picture's checksum.
    private func sendDrawn(_ dir: URL, of file: CloudFile, api: CloudAPI, me: CloudUser) async throws -> [String] {
        struct Listing: Decodable {
            struct Page: Decodable { var n: Int; var w: Double; var h: Double }
            var count: Int
            var pages: [Page]
        }
        let raw = try Data(contentsOf: dir.appendingPathComponent("pages.json"))
        let listing = try JSONDecoder().decode(Listing.self, from: raw)
        let regions = ((try? JSONSerialization.jsonObject(with: raw)) as? [String: Any])?["regions"] as? [Any] ?? []
        let engine = CloudEngine(api: api, me: me, piece: 8 << 20, ledger: CloudLedger(), server: [])
        var blobs: [String: URL] = [:]
        func keep(_ name: String) throws -> String {
            let url = dir.appendingPathComponent(name)
            guard let sha = CloudEngine.sha(of: url) else { throw CloudFailure(reason: "Couldn’t read a page") }
            blobs[sha] = url
            return sha
        }
        var pages: [[String: Any]] = [], images: [String] = []
        for (i, pg) in listing.pages.enumerated() {
            let image = try keep("\(pg.n).jpg")
            images.append(image)
            pages.append(["n": pg.n, "pdf": try keep("\(pg.n).pdf"), "image": image, "thumb": try keep("\(pg.n).thumb.jpg"),
                          "w": pg.w, "h": pg.h, "regions": regions[safe: i] ?? []])
        }
        var body: [String: Any] = ["rev": file.rev, "count": listing.count, "pages": pages]
        if listing.count > 0 { body["stories"] = try keep("stories.json") }
        let payload = try JSONSerialization.data(withJSONObject: body)
        for round in 0..<3 {
            let (data, status) = try await api.send("POST", "/files/\(file.id)/pages" + Self.deviceQuery, body: payload)
            try CloudAPI.check(status, data)
            guard let missing = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["missing"] as? [String] else { return images }
            if round == 2 { break }
            for sha in missing {
                guard let url = blobs[sha] else { continue }
                let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
                try await engine.put(url, sha: sha, size: size)
            }
        }
        throw CloudFailure(reason: "Server not answering")
    }
}

/// `Typeset --draw-pages <file.typeset> --out <folder>`: the file's pages, each as `N.pdf`, `N.jpg` and
/// `N.thumb.jpg`, with `pages.json` (how many, their sizes, where each story sits) and `stories.json`. No window,
/// nothing kept; what `CloudSync.drawSpare` runs.
enum DrawPages {
    @MainActor
    static func run(_ args: [String]) -> Int32 {
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
        guard let file = value("--draw-pages"), let to = value("--out") else { return 1 }
        let fm = FileManager.default, out = URL(fileURLWithPath: to, isDirectory: true)
        let media = fm.temporaryDirectory.appendingPathComponent("typeset-draw-media-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: media) }
        do {
            try fm.createDirectory(at: out, withIntermediateDirectories: true)
            try fm.createDirectory(at: media, withIntermediateDirectories: true)
            let issue = try IssueFile.read(URL(fileURLWithPath: file), mediaDir: media)
            // an issue that hasn't been laid out has no pages to show
            let composer = Composer()
            let pages = issue.layout == nil ? [] : composer.compose(issue)
            // for checking another typesetter against this one: how each story was copyfit
            if let dump = ProcessInfo.processInfo.environment["TYPESET_FITS"] {
                var fits: [String: Any] = [:]
                for (id, f) in composer.settings {
                    let info = composer.fits[id]
                    fits[id.uuidString] = ["level": f.level, "local": Dictionary(uniqueKeysWithValues: f.local.map { (String($0.key), ["from": $0.value.from, "level": $0.value.level]) }),
                                           "used": info?.used ?? 0, "room": info?.room ?? 0, "overset": info?.overset ?? 0]
                }
                try? JSONSerialization.data(withJSONObject: fits, options: [.sortedKeys, .prettyPrinted]).write(to: URL(fileURLWithPath: dump))
            }
            let parts = CloudSync.readerParts(issue: issue, pages: pages)
            var list: [[String: Any]] = []
            for (i, page) in pages.enumerated() {
                try autoreleasepool {
                    guard let pdf = PDFExport.data(for: page), let jpg = PDFExport.picture(of: page),
                          let small = PDFExport.picture(of: page, width: 420, quality: 0.6) else { throw CloudFailure(reason: "Couldn’t draw a page") }
                    try pdf.write(to: out.appendingPathComponent("\(i + 1).pdf"))
                    try jpg.write(to: out.appendingPathComponent("\(i + 1).jpg"))
                    try small.write(to: out.appendingPathComponent("\(i + 1).thumb.jpg"))
                    list.append(["n": i + 1, "w": HouseStyle.page.width, "h": HouseStyle.page.height])
                }
            }
            try JSONSerialization.data(withJSONObject: parts.stories, options: [.sortedKeys]).write(to: out.appendingPathComponent("stories.json"))
            try JSONSerialization.data(withJSONObject: ["count": pages.count, "pages": list, "regions": parts.regions])
                .write(to: out.appendingPathComponent("pages.json"), options: .atomic)
            return 0
        } catch {
            FileHandle.standardError.write("draw-pages: \(error)\n".data(using: .utf8)!)
            return 2
        }
    }
}
