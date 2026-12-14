import AppKit
import ImageIO

/// `Typeset --fetch <poly.rpi.edu link or headline> [--json] [--photos <folder>] [--no-page]`: what Add from Link
/// or Update reads for one story. With --photos the pictures are downloaded into the folder the way the app
/// downloads them, each one reported; with --json everything read is printed as JSON, the whole body included;
/// with --no-page the story's page is left unread, as when it can't be reached. Exits 1 when the story couldn't
/// be read and 2 when a picture couldn't be downloaded.
extension PolyWeb {
    static func headless(_ args: [String]) -> Int32 {
        guard let i = args.firstIndex(of: "--fetch"), args.count > i + 1 else { return 64 }
        let link = args[i + 1]
        let asJSON = args.contains("--json")
        let folder = args.firstIndex(of: "--photos").flatMap { args.count > $0 + 1 ? URL(fileURLWithPath: args[$0 + 1], isDirectory: true) : nil }
        let page = !args.contains("--no-page")
        let done = DispatchSemaphore(value: 0)
        let status = Status()
        Task.detached {
            status.value = await run(link, asJSON: asJSON, photos: folder, page: page)
            done.signal()
        }
        // what Newsroom has is kept on the main thread, so that goes on running while this waits
        while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        return status.value
    }

    private final class Status: @unchecked Sendable { var value: Int32 = 0 }

    private static func run(_ link: String, asJSON: Bool, photos folder: URL?, page: Bool) async -> Int32 {
        var out: [String: Any] = [:]
        var status: Int32 = 0
        do {
            // Newsroom first, when Cloud Sync is signed in, as Add and Sync do
            var asked = Article(); asked.headline = link
            if PolyWeb.slug(in: link) != nil { asked.source = link }
            if Newsroom.ready { try await Newsroom.shared.refresh() }
            let s: Story
            if let project = Newsroom.shared.story(for: asked, file: nil) {
                s = try await Newsroom.story(project)
            } else {
                var slug = PolyWeb.slug(in: link)
                if slug == nil { slug = try await PolyWeb.slug(forHeadline: link) }
                guard let slug else { throw Failure.notFound("A story with that headline") }
                s = try await story(slug: slug, page: page)
            }
            out = ["from": s.origin == nil ? "website" : "newsroom", "project": s.origin?.project ?? "", "mark": Newsroom.mark(s.body), "slug": s.page?.lastPathComponent ?? "", "page": (s.page?.absoluteString ?? ""), "desk": s.desk.rawValue, "kicker": s.kicker, "headline": s.headline,
                   "author": s.author, "authorTitle": s.authorTitle, "body": s.body, "leftOut": s.leftOut,
                   "photos": s.photos.map { ["url": $0.url.absoluteString, "filename": $0.filename, "caption": $0.caption,
                                             "credit": $0.credit, "media": $0.media as Any? ?? NSNull()] as [String: Any] }]
            if !asJSON {
                print("from      \(s.origin == nil ? "website" : "newsroom")")
                print("page      \((s.page?.absoluteString ?? ""))\ndesk      \(s.desk.rawValue)\nkicker    \(s.kicker)\nheadline  \(s.headline)")
                print("byline    \(s.author) — \(s.authorTitle)\nbody      \(s.body.count) paragraphs, \(s.body.joined(separator: " ").split(separator: " ").count) words")
                for p in s.photos { print("photo     \(p.filename) | \(p.caption) | \(p.credit)") }
                for l in s.leftOut { print("left out  \(l)") }
            }
            if let folder {
                let got = await pictures(s.photos, into: folder, keeping: [])
                var rows: [[String: Any]] = []
                for p in got.photos {
                    let name = URL(fileURLWithPath: p.path).lastPathComponent
                    let data = (try? Data(contentsOf: URL(fileURLWithPath: p.path))) ?? Data()
                    let image = NSImage(contentsOfFile: p.path)
                    let rep = image?.representations.first
                    rows.append(["ok": true, "file": name, "path": p.path, "bytes": data.count, "type": imageType(data) ?? "",
                                 "width": rep?.pixelsWide ?? 0, "height": rep?.pixelsHigh ?? 0, "opens": image?.isValid == true,
                                 "caption": p.caption, "credit": p.credit])
                    if !asJSON { print("saved     \(name) | \(data.count) bytes | \(rep?.pixelsWide ?? 0)×\(rep?.pixelsHigh ?? 0)") }
                }
                for m in got.missed {
                    rows.append(["ok": false, "filename": m.photo.filename, "url": m.photo.url.absoluteString, "why": m.why])
                    if !asJSON { print("missed    \(m.photo.filename) | \(m.why)") }
                }
                out["downloads"] = rows
                if let line = report(got.missed, of: s.photos.count) {
                    out["report"] = line
                    if !asJSON { print("error     \(line)") }
                    status = 2
                }
            }
        } catch {
            let why = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            out["error"] = why
            if !asJSON { print("error     \(why)") }
            status = 1
        }
        if asJSON, let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            print(String(decoding: data, as: UTF8.self))
        }
        return status
    }
}
