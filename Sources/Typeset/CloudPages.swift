import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

// The pages of the open issue, sent to the sync server a while after the editing stops: each page as its own PDF
// and as a picture for the website's reader, with where each story sits on it and the stories' words, so the
// reader can lift a story off the page. Only pages that look different from last time are sent.

extension PDFExport {
    /// One page as a PDF of its own.
    static func data(for page: ComposedPage) -> Data? {
        let out = NSMutableData()
        var box = CGRect(origin: .zero, size: HouseStyle.page)
        guard let consumer = CGDataConsumer(data: out),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextCreator: "Typeset"] as CFDictionary) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.translateBy(x: 0, y: box.height)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        page.draw(guides: false)
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
        return out as Data
    }

    /// One page as a JPEG `width` pixels across, on white.
    static func picture(of page: ComposedPage, width: Int = 1800, quality: Double = 0.72) -> Data? {
        let size = HouseStyle.page, scale = CGFloat(width) / size.width
        let height = Int((size.height * scale).rounded())
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        page.draw(guides: false)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}

extension CloudSync {
    /// What the reader needs besides the pictures: where each story sits on each page (as fractions of the page),
    /// and the stories themselves.
    static func readerParts(issue: Issue, pages: [ComposedPage]) -> (regions: [[[String: Any]]], stories: [String: Any]) {
        let size = HouseStyle.page
        var regions: [[[String: Any]]] = [], on: [Article.ID: [Int]] = [:]
        let layout = issue.layout?.pages ?? []
        for (i, page) in pages.enumerated() {
            var list: [[String: Any]] = []
            for block in layout[safe: i]?.readingOrder ?? [] {
                guard let r = page.storyFrames[block.id], r.width > 4, r.height > 4 else { continue }
                list.append(["story": block.article.uuidString, "x": r.minX / size.width, "y": r.minY / size.height,
                             "w": r.width / size.width, "h": r.height / size.height])
                if on[block.article]?.last != i + 1 { on[block.article, default: []].append(i + 1) }
            }
            regions.append(list)
        }
        var stories: [String: Any] = [:]
        for a in issue.articles {
            guard let pagesOn = on[a.id] else { continue }
            var s: [String: Any] = [
                "headline": a.headline, "pages": pagesOn,
                "body": a.body.filter { !$0.trimmed.isEmpty }.map { ["text": $0, "sub": Markup.isSubhead($0)] as [String: Any] },
            ]
            let kicker = a.kicker.trimmed.isEmpty ? a.desk.rawValue : a.kicker
            s["kicker"] = kicker
            let by = [a.author.trimmed, a.authorTitle.trimmed].filter { !$0.isEmpty }.joined(separator: ", ")
            if !by.isEmpty { s["byline"] = by }
            stories[a.id.uuidString] = s
        }
        return (regions, stories)
    }

    /// Draws the open issue's pages and sends the ones that changed.
    @MainActor
    func sendPages() async {
        guard let server = Self.server, let token, let store, !store.isEditingTemplate,
              let path = store.fileURL?.standardizedFileURL.path, var entry = ledger.files[path], entry.rev > 0, entry.theirs != true,
              store.issue.layout != nil else { return }
        if running || store.isEdited { schedulePages(after: 6); return }          // after the file itself has gone up
        let digest = store.currentDigest()
        if entry.pageImages != nil, entry.pagesDigest == digest { return }
        let pages = store.composedPages
        if pages.isEmpty { return }
        if pages.contains(where: \.provisional) { schedulePages(after: 5); return }

        running = true
        defer { running = false; if again { again = false; kick() } }
        let api = CloudAPI(server: server, token: token)
        let engine = CloudEngine(api: api, me: user ?? CloudUser(id: "", name: "", email: ""), piece: 8 << 20, ledger: CloudLedger(), server: [])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("typeset-pages-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        do {
            let parts = Self.readerParts(issue: store.issue, pages: pages)
            var blobs: [String: (URL, Int)] = [:]
            func keep(_ data: Data) -> String {
                let sha = CloudEngine.sha(data)
                if blobs[sha] == nil {
                    let url = dir.appendingPathComponent(sha)
                    try? data.write(to: url)
                    blobs[sha] = (url, data.count)
                }
                return sha
            }
            var images: [String] = [], changed: [[String: Any]] = []
            for (i, page) in pages.enumerated() {
                guard let jpg = PDFExport.picture(of: page) else { throw CloudFailure(reason: "Couldn’t draw a page") }
                let sha = CloudEngine.sha(jpg)
                images.append(sha)
                if entry.pageImages?[safe: i] != sha, let pdf = PDFExport.data(for: page), let small = PDFExport.picture(of: page, width: 420, quality: 0.6) {
                    _ = keep(jpg)
                    changed.append(["n": i + 1, "pdf": keep(pdf), "image": sha, "thumb": keep(small), "w": HouseStyle.page.width, "h": HouseStyle.page.height,
                                    "regions": parts.regions[safe: i] ?? []])
                }
                await Task.yield()                                   // the window stays live between pages
                try? await Task.sleep(for: .milliseconds(15))
            }
            let stories = keep(try JSONSerialization.data(withJSONObject: parts.stories, options: [.sortedKeys]))
            let body = try JSONSerialization.data(withJSONObject: ["rev": LiveIssue.shared.version(of: path) ?? entry.rev, "count": pages.count, "pages": changed, "stories": stories])
            if case .complete = state { state = .syncing }
            for _ in 0..<3 {
                let (data, status) = try await api.send("POST", "/files/\(entry.id)/pages", body: body)
                try CloudAPI.check(status, data)
                let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                guard let missing = reply?["missing"] as? [String] else { break }
                for sha in missing { if let b = blobs[sha] { try await engine.put(b.0, sha: sha, size: b.1) } }
            }
            entry = ledger.files[path] ?? entry
            entry.pageImages = images
            entry.pagesDigest = digest
            ledger.files[path] = entry
            saveLedger()
            if case .syncing = state { state = .complete }
        } catch {
            let f = CloudAPI.failure(error)
            state = f.waiting ? .waiting(f.reason) : .problem(f.reason)
            schedulePages(after: 30)
        }
    }
}
