import Foundation

/// `Typeset --cloud --email <e> --password <p> [--pages <file.typeset>]`: one Cloud Sync pass without a window, for
/// checking the engine against a test server. The server comes from `TYPESET_SYNC_SERVER`, the files from
/// `TYPESET_ISSUE_DIRS`, what's remembered from `GALLEY_DATA_DIR`, and versions that come down go to
/// `TYPESET_CLOUD_DIR`. With `--pages`, that file's pages are drawn and sent as well; with `--spare`,
/// versions the server says have no pages are drawn as an idle Mac would (`TYPESET_SPARE=always` skips the idle check).
enum CloudHeadless {
    static func run(_ args: [String]) -> Int32 {
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
        guard let server = CloudSync.server else { print("no server: set TYPESET_SYNC_SERVER"); return 1 }
        var code: Int32 = 0
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            defer { done.signal() }
            do {
                struct Reply: Decodable { var token: String; var user: CloudUser }
                let body = try JSONSerialization.data(withJSONObject: ["email": value("--email") ?? "", "password": value("--password") ?? "", "device": CloudSync.device])
                let (data, status) = try await CloudAPI(server: server, token: nil).send("POST", "/login", body: body)
                try CloudAPI.check(status, data)
                let me = try JSONDecoder().decode(Reply.self, from: data)
                let api = CloudAPI(server: server, token: me.token)
                if args.contains("--save-session") { CloudSync.saveSession(server: server, token: me.token, user: me.user); print("signed in as \(me.user.name)"); return }
                struct Status: Decodable { var busy: String?; var piece: Int }
                struct Listing: Decodable { var files: [CloudFile] }
                let st: Status = try await api.get("/status")
                if let busy = st.busy { print("waiting: \(busy)"); code = 3; return }
                let listing: Listing = try await api.get("/files")
                var paths: [String] = []
                for folder in IssueShelf.folders {
                    for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) ?? .init()
                    where url.pathExtension == IssueFile.fileExtension && !url.lastPathComponent.hasPrefix(".") { paths.append(url.standardizedFileURL.path) }
                }
                var ledger = CloudLedger()
                if let d = try? Data(contentsOf: CloudSync.ledgerURL), let l = try? JSONDecoder().decode(CloudLedger.self, from: d) { ledger = l }
                var engine = CloudEngine(api: api, me: me.user, piece: st.piece, ledger: ledger, server: listing.files)
                let out = try await engine.run(paths: paths, started: {})
                ledger = out.ledger
                try JSONEncoder().encode(ledger).write(to: CloudSync.ledgerURL, options: .atomic)
                for (path, e) in ledger.files.sorted(by: { $0.key < $1.key }) {
                    print("\(URL(fileURLWithPath: path).lastPathComponent)\tid \(e.id.prefix(8))\trev \(e.rev)\(e.forkedFrom.map { "\tfork of \($0.prefix(8))" } ?? "")")
                }
                print("sent: \(out.sent)  written: \(out.written.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted())  others: \(listing.files.filter { $0.owner.id != me.user.id }.count)")
                if let f = out.failure { print("failed: \(f.reason)"); code = 2 }

                if let file = value("--pages") {
                    let path = URL(fileURLWithPath: file).standardizedFileURL.path
                    guard let entry = ledger.files[path], entry.rev > 0 else { print("pages: that file isn't synced"); code = 2; return }
                    let media = FileManager.default.temporaryDirectory.appendingPathComponent("typeset-cloud-media-" + UUID().uuidString)
                    try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
                    let sent: Int = try await MainActor.run {
                        let issue = try IssueFile.read(URL(fileURLWithPath: path), mediaDir: media)
                        let pages = Composer().compose(issue)
                        let parts = CloudSync.readerParts(issue: issue, pages: pages)
                        var list: [[String: Any]] = []
                        var blobs: [String: Data] = [:]
                        for (i, page) in pages.enumerated() {
                            guard let jpg = PDFExport.picture(of: page), let pdf = PDFExport.data(for: page), let small = PDFExport.picture(of: page, width: 420, quality: 0.6) else { continue }
                            blobs[CloudEngine.sha(jpg)] = jpg; blobs[CloudEngine.sha(pdf)] = pdf; blobs[CloudEngine.sha(small)] = small
                            list.append(["n": i + 1, "pdf": CloudEngine.sha(pdf), "image": CloudEngine.sha(jpg), "thumb": CloudEngine.sha(small), "w": HouseStyle.page.width,
                                         "h": HouseStyle.page.height, "regions": parts.regions[i]])
                        }
                        let stories = try JSONSerialization.data(withJSONObject: parts.stories, options: [.sortedKeys])
                        blobs[CloudEngine.sha(stories)] = stories
                        headlessPages = (list, blobs, CloudEngine.sha(stories))
                        return pages.count
                    }
                    let (list, blobs, stories) = headlessPages
                    let payload = try JSONSerialization.data(withJSONObject: ["rev": entry.rev, "count": sent, "pages": list, "stories": stories])
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("typeset-pages-" + UUID().uuidString)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    for _ in 0..<3 {
                        let (d, s) = try await api.send("POST", "/files/\(entry.id)/pages", body: payload)
                        try CloudAPI.check(s, d)
                        guard let missing = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["missing"] as? [String] else { break }
                        for sha in missing {
                            guard let b = blobs[sha] else { continue }
                            let u = dir.appendingPathComponent(sha)
                            try b.write(to: u)
                            try await engine.put(u, sha: sha, size: b.count)
                        }
                    }
                    let total = blobs.values.reduce(0) { $0 + $1.count }
                    print("pages: \(sent) sent, \(total / 1024) KB")
                }
                if args.contains("--spare") {
                    await CloudSync.shared.spareOnce(token: me.token, user: me.user)
                    print("spare: done")
                }
            } catch {
                print("failed: \(CloudAPI.failure(error).reason) (\(error))")
                code = 2
            }
        }
        // page drawing runs on the main thread while this waits
        while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        return code
    }
    nonisolated(unsafe) private static var headlessPages: ([[String: Any]], [String: Data], String) = ([], [:], "")
}
