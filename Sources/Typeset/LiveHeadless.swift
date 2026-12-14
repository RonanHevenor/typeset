import AppKit
import SwiftUI

/// `GALLEY_DATA_DIR=<scratch> Typeset --live`: the app's own store and its line to the server without a window, told
/// what to do a line at a time, for checking what several people at once come to. Each answer is one line.
enum LiveHeadless {
    private static var watching: [String] = []
    private static var window: NSWindow?
    static func run() -> Int32 {
        guard ProcessInfo.processInfo.environment["GALLEY_DATA_DIR"] != nil, CloudSync.server != nil else { print("set GALLEY_DATA_DIR and TYPESET_SYNC_SERVER"); return 1 }
        NSApplication.shared.setActivationPolicy(.prohibited)
        setvbuf(stdout, nil, _IOLBF, 0)
        let store = IssueStore(), undo = UndoManager()
        store.undoManager = undo
        CloudSync.shared.begin(store: store)
        let t = Timer(timeInterval: 0.002, repeats: true) { _ in
            guard !watching.isEmpty else { return }
            watching.removeAll { w in
                guard store.issue.articles.contains(where: { $0.headline.contains(w) || $0.body.contains { $0.contains(w) } }) else { return false }
                print("saw \(w) \(Int(Date().timeIntervalSince1970 * 1000))"); return true
            }
        }
        RunLoop.main.add(t, forMode: .common)
        Thread.detachNewThread {
            while let line = readLine() { DispatchQueue.main.async { Task { @MainActor in await told(line, store, undo) } } }
            DispatchQueue.main.async { exit(0) }
        }
        withExtendedLifetime(undo) { NSApplication.shared.run() }
        return 0
    }

    @MainActor private static func told(_ line: String, _ store: IssueStore, _ undo: UndoManager) async {
        let p = line.split(separator: " ", maxSplits: 3).map(String.init)
        func i() -> Int { p[safe: 1].flatMap(Int.init) ?? 0 }
        func now() -> Int { Int(Date().timeIntervalSince1970 * 1000) }
        func done() { store.saveNow(); print("done \(now())") }
        switch p.first {
        case "files": for (path, e) in CloudSync.shared.ledger.files { print("\(e.id) \(e.rev) \(path)") }; for f in CloudSync.shared.others { print("\(f.id) other \(f.title)") }; print("done")
        case "join":
            guard let f = CloudSync.shared.others.first(where: { $0.id == p[safe: 1] }) else { print("no such file"); return }
            do { try store.open(try await CloudSync.shared.join(f)); print("done") } catch { print("failed \(error)") }
        case "open": do { try store.open(URL(fileURLWithPath: String(line.dropFirst(5)))); print("done") } catch { print("failed \(error)") }
        case "type":            // type <story> <letters in> <words>: into its first paragraph
            guard store.issue.articles.indices.contains(i()), !store.issue.articles[i()].body.isEmpty else { print("no such story"); return }
            let s = store.issue.articles[i()].body[0] as NSString, at = min(Int(p[safe: 2] ?? "") ?? 0, s.length)
            store.issue.articles[i()].body[0] = s.replacingCharacters(in: NSRange(location: at, length: 0), with: p[safe: 3] ?? "")
            done()
        case "headline": store.issue.articles[i()].headline = p.dropFirst(2).joined(separator: " "); done()
        case "delete": store.issue.articles.remove(at: i()); done()
        case "photo":
            var photo = Photo(path: String(p.dropFirst(2).joined(separator: " ")))
            photo.caption = "A picture"
            store.issue.articles[i()].photos.append(photo); done()
        case "point":           // point <page> <x> <y>: the mouse is there; with no page it's on none
            let q = line.split(separator: " ").compactMap { Double($0) }
            let page = q.count == 3 ? store.issue.layout?.pages[safe: Int(q[0])] : nil
            LivePages.put = .some(page.map { .obj(["page": .str($0.id.uuidString), "x": .num(q[1]), "y": .num(q[2])]) } ?? .null)
            print("done")
        case "mice": print(LiveIssue.shared.spots.map { n, s in "\(LiveIssue.shared.peers.first { $0.id == n }?.first ?? "?") \(s.x) \(s.y)" }); print("done")
        case "nudge":           // the first frame on the first page, so many points along
            guard var l = store.issue.layout, !l.pages.isEmpty, !l.pages[0].stories.isEmpty else { print("no pages"); return }
            l.pages[0].stories[0].frame.x += Double(i()); store.issue.layout = l; done()
        case "undo": undo.undo(); done()
        case "redo": undo.redo(); done()
        case "watch": watching.append(String(line.dropFirst(6))); print("watching")
        case "drag": if i() == 1 { store.beginEdit() } else { store.endEdit("Move") }; print("done")
        case "show":
            let a = store.issue.articles
            print("\(a.count) stories; \(LiveIssue.shared.phase.map { "\($0)" } ?? "no line"); with \(LiveIssue.shared.peers.map(\.name))")
            if let s = a[safe: i()] { print("  \(s.headline) | \(s.body.first?.prefix(260) ?? "") | pictures \(s.photos.map { FileManager.default.fileExists(atPath: $0.path) })") }
            if let f = store.issue.layout?.pages.first?.stories.first { print("  first frame at \(f.frame.x)") }
            print("done")
        case "picture":         // picture <stories|pages> <file>: the window as it'd be, drawn to a file
            store.issue.stage = p[safe: 1] == "pages" ? .pages : .stories
            store.selection = store.issue.articles.first?.id
            let host = NSHostingView(rootView: ContentView().environment(store))
            let w = window ?? NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1280, height: 860), styleMask: [.titled], backing: .buffered, defer: false)
            window = w
            w.contentView = host
            w.setFrame(NSRect(x: -20000, y: -20000, width: 1280, height: 860), display: true)
            w.orderBack(nil)
            try? await Task.sleep(for: .seconds(3))
            PeerFields.redraw()
            host.layoutSubtreeIfNeeded()
            if let r = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: p.dropFirst(2).joined(separator: " ")))
            }
            print("done")
        case "sum":
            var issue = store.issue
            issue.stage = .stories
            var c = LiveCodec()
            for ph in issue.articles.flatMap(\.photos) { c.pair(ph.id.uuidString, ph.path) }
            for x in issue.extras { c.pair(x.id.uuidString, x.path) }
            print("sum \(Merge.sum(c.encode(issue).0))")
        case "cost":
            let a = LiveCodec.plain(store.issue), t0 = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<20 { _ = LiveCodec.plain(store.issue) }
            let t1 = DispatchTime.now().uptimeNanoseconds
            var j = store.issue; if !j.articles.isEmpty { j.articles[0].headline += "x" }
            let b = LiveCodec.plain(j), t2 = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<20 { _ = Merge.diff(a, b) }
            let t3 = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<20 { _ = LiveCodec.issue(b) }
            let t4 = DispatchTime.now().uptimeNanoseconds
            func ms(_ x: UInt64, _ y: UInt64) -> String { String(format: "%.1f ms", Double(y - x) / 20e6) }
            print("writing it out \(ms(t0, t1)), comparing \(ms(t2, t3)), reading it in \(ms(t3, t4)), \(a.data(seed: true).count) bytes")
        default: print("what?")
        }
    }
}
