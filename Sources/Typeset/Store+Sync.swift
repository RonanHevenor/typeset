import AppKit

/// The parts of a story that can be synced, each a column of the Sync & Priority table.
enum SyncPart: String, CaseIterable, Identifiable, Hashable {
    case headline, kicker, author, authorTitle, text, photos, captions
    var id: String { rawValue }
    var title: String {
        switch self {
        case .headline: "Headline"; case .kicker: "Kicker"; case .author: "Author"; case .authorTitle: "Title"
        case .text: "Text"; case .photos: "Photos"; case .captions: "Captions"
        }
    }
    /// What a story takes in a sync unless it's unticked. The headline and kicker are written for print,
    /// so they start unticked.
    static let usual: Set<SyncPart> = [.author, .authorTitle, .text, .photos, .captions]
}

/// Where a story stands against Newsroom (or the website, for one Newsroom doesn't have), as the Sync & Priority step shows it.
enum SyncState {
    /// In line to be looked up.
    case waiting
    case checking
    /// Found. `differs`: the parts where the website has something else, with a word on what ("+42 words", "2 new").
    /// `applied`: the parts just taken from the website. `note`: what didn't arrive (a photo that wouldn't download).
    case found(story: PolyWeb.Story, differs: [SyncPart: String], applied: Set<SyncPart>, note: String?)
    /// No story in Newsroom or on the website has its link or its headline.
    case missing
    case failed(String)
    case updating

    var isBusy: Bool { switch self { case .waiting, .checking, .updating: true; default: false } }
    var differs: [SyncPart: String] { if case .found(_, let d, _, _) = self { d } else { [:] } }
    var applied: Set<SyncPart> { if case .found(_, _, let a, _) = self { a } else { [] } }
}

/// Sync: every ticked story is looked up in Newsroom, and on the website if it isn't there, one row at a time as you
/// watch, and its ticked parts are taken. Check does the looking up alone and marks what differs.
extension IssueStore {
    /// The parts where the website has something a sync would bring in: the same comparisons `apply` makes.
    static func differences(_ a: Article, _ s: PolyWeb.Story) -> [SyncPart: String] {
        var out: [SyncPart: String] = [:]
        if !s.headline.isEmpty, s.headline != a.headline { out[.headline] = "differs" }
        if !s.kicker.isEmpty, s.kicker != a.kicker { out[.kicker] = a.kicker.isEmpty ? "new" : "differs" }
        if !s.author.isEmpty, s.author != a.author { out[.author] = "differs" }
        if !s.authorTitle.isEmpty, s.authorTitle != a.authorTitle { out[.authorTitle] = a.authorTitle.isEmpty ? "new" : "differs" }
        if !s.body.isEmpty, s.body != a.body {
            let was = a.wordCount, now = s.body.joined(separator: " ").split(whereSeparator: { $0.isWhitespace }).count
            out[.text] = now == was ? "edited" : "\(now > was ? "+" : "−")\(abs(now - was)) words"
        }
        let m = matched(a.photos, s.photos)
        if !m.new.isEmpty { out[.photos] = "\(m.new.count) new" }
        let captions = m.pairs.filter { p, w in (!w.caption.isEmpty && w.caption != p.caption) || (!w.credit.isEmpty && w.credit != p.credit) }.count
        if captions > 0 { out[.captions] = "\(captions) differ" + (captions == 1 ? "s" : "") }
        return out
    }

    /// The story's photos paired with the website's, and the website's that the story doesn't have.
    static func matched(_ photos: [Photo], _ web: [PolyWeb.WebPhoto]) -> (pairs: [(Photo, PolyWeb.WebPhoto)], new: [PolyWeb.WebPhoto]) {
        let fm = FileManager.default
        var used = Set<Photo.ID>(), pairs: [(Photo, PolyWeb.WebPhoto)] = [], new: [PolyWeb.WebPhoto] = []
        for w in web {
            if let p = photos.first(where: { !used.contains($0.id) && PolyWeb.matches($0, w) && fm.fileExists(atPath: $0.path) }) {
                used.insert(p.id); pairs.append((p, w))
            } else { new.append(w) }
        }
        return (pairs, new)
    }

    // MARK: what to sync

    func syncs(_ id: Article.ID, _ part: SyncPart) -> Bool { (syncParts[id] ?? SyncPart.usual).contains(part) }

    func setSync(_ on: Bool, _ id: Article.ID, _ part: SyncPart) {
        var s = syncParts[id] ?? SyncPart.usual
        if on { s.insert(part) } else { s.remove(part) }
        syncParts[id] = s
    }

    /// A whole row: every part of one story.
    func setSync(_ on: Bool, story id: Article.ID) { syncParts[id] = on ? Set(SyncPart.allCases) : [] }

    /// A whole column: one part of every story.
    func setSync(_ on: Bool, part: SyncPart) { for a in issue.articles { setSync(on, a.id, part) } }

    func setSyncAll(_ on: Bool) { for a in issue.articles { setSync(on, story: a.id) } }

    /// true: every box ticked, false: none, nil: some.
    func rowTicks(_ id: Article.ID) -> Bool? {
        let n = (syncParts[id] ?? SyncPart.usual).count
        return n == SyncPart.allCases.count ? true : n == 0 ? false : nil
    }
    func columnTicks(_ part: SyncPart) -> Bool? {
        let n = issue.articles.filter { syncs($0.id, part) }.count
        return issue.articles.isEmpty || n == 0 ? false : n == issue.articles.count ? true : nil
    }
    func allTicks() -> Bool? {
        let rows = issue.articles.map { rowTicks($0.id) }
        return rows.allSatisfy { $0 == true } && !rows.isEmpty ? true : rows.allSatisfy { $0 == false } ? false : nil
    }

    /// How the run stands: stories answered of those asked, how many have a ticked part that still differs, how
    /// many were just synced, and how many the website doesn't have.
    var syncCounts: (done: Int, total: Int, differ: Int, synced: Int, missing: Int) {
        var c = (0, 0, 0, 0, 0)
        for a in issue.articles {
            guard let s = sync[a.id] else { continue }
            c.1 += 1
            switch s {
            case .waiting, .checking, .updating: break
            case .found(_, let d, let applied, _):
                c.0 += 1
                if !Set(d.keys).isDisjoint(with: syncParts[a.id] ?? SyncPart.usual) { c.2 += 1 }
                if !applied.isEmpty { c.3 += 1 }
            case .missing, .failed: c.0 += 1; c.4 += 1
            }
        }
        return c
    }

    // MARK: the run

    /// Look the stories up on the website, three at a time, each row showing where it stands as its answer comes
    /// in. With `apply`, each one found takes its ticked parts from the site straight away; one undo puts every
    /// story back. Stories with nothing ticked are left out of a sync.
    func syncStories(apply: Bool) {
        guard !syncing, !issue.articles.isEmpty else { return }
        let ids = issue.articles.map(\.id).filter { !apply || rowTicks($0) != false }
        guard !ids.isEmpty else { NSSound.beep(); return }
        syncing = true
        for id in ids { sync[id] = .waiting }
        let before = issue.articles
        syncTask = Task { @MainActor [weak self] in
            await self?.askNewsroom()
            var next = 0
            await withTaskGroup(of: Void.self) { group in
                func start() {
                    guard next < ids.count else { return }
                    let id = ids[next]; next += 1
                    group.addTask { @MainActor in
                        await self?.check(id, alone: false)
                        if apply, !Task.isCancelled { await self?.apply(id) }
                    }
                }
                for _ in 0..<3 { start() }
                while await group.next() != nil {
                    if Task.isCancelled { group.cancelAll(); break }
                    start()
                }
            }
            guard let self else { return }
            for id in ids where self.sync[id]?.isBusy == true { self.sync[id] = nil }     // stopped before its turn
            if apply, self.issue.articles != before {
                self.registerArticlesUndo(before, self.issue.articles, "Sync Stories")
                self.scheduleSave()
            }
            self.syncing = false
            self.syncTask = nil
        }
    }

    func stopSync() { syncTask?.cancel() }

    /// The open issue's id on the server, which Newsroom's ties go by.
    var cloudFile: String? { (fileURL?.standardizedFileURL.path).flatMap { CloudSync.shared.ledger.files[$0]?.id } }

    /// Newsroom's stories and which of them this issue has, as they are now. Whether it answered.
    @MainActor @discardableResult
    func askNewsroom() async -> Bool {
        guard Newsroom.ready else { return false }
        do {
            try await Newsroom.shared.refresh()
            try await Newsroom.shared.follow(issue.articles)
            return true
        } catch { return false }
    }

    /// Whether a story has been written on in Newsroom since its words came into the issue.
    func isNewer(_ a: Article) -> Bool { Newsroom.shared.tie(a, file: cloudFile).map { $0.hash != $0.now.hash } ?? false }

    /// The words of an article are this version of a story in Newsroom: the two are tied.
    @MainActor
    func tie(_ a: Article, to story: PolyWeb.Story, newer: Bool = false) {
        guard let o = story.origin, a.body == story.body else { return }
        Newsroom.shared.remember(a, is: o, file: cloudFile, newer: newer)
    }

    /// One story against Newsroom, or the website when Newsroom doesn't have it. `alone`: not part of a run, which
    /// has asked Newsroom for its stories already.
    @MainActor
    func check(_ id: Article.ID, alone: Bool = true) async {
        guard let a = article(id) else { sync[id] = nil; return }
        if Task.isCancelled { return }
        sync[id] = .checking
        if alone { await askNewsroom() }
        do {
            let story: PolyWeb.Story
            if let project = Newsroom.shared.story(for: a, file: cloudFile) {
                story = try await Newsroom.story(project, page: Newsroom.shared.tie(a, file: cloudFile)?.page)
            } else if let why = Newsroom.shared.problem, Newsroom.ready {
                sync[id] = .failed(why); return          // it may well be there: nothing older is taken in its place
            } else {
                guard PolyWeb.enabled else { sync[id] = .missing; return }
                var slug = PolyWeb.slug(in: a.source)
                if slug == nil { slug = try await PolyWeb.slug(forHeadline: a.headline) }
                guard let slug else { sync[id] = .missing; return }
                story = try await PolyWeb.story(slug: slug)
            }
            guard let i = issue.articles.firstIndex(where: { $0.id == id }) else { sync[id] = nil; return }      // deleted meanwhile
            // found by its headline: it keeps the link, so the next check goes straight to it
            if let page = story.page, issue.articles[i].source != page.absoluteString {
                issue.articles[i].source = page.absoluteString
                scheduleSave()
            }
            tie(issue.articles[i], to: story)
            sync[id] = .found(story: story, differs: Self.differences(issue.articles[i], story), applied: [], note: nil)
        } catch is CancellationError {
            sync[id] = nil
        } catch let e as CloudFailure {
            sync[id] = Task.isCancelled ? nil : .failed(e.reason)
        } catch let e as PolyWeb.Failure {
            if case .notFound = e { sync[id] = .missing } else { sync[id] = .failed(e.errorDescription ?? "Couldn't be read") }
        } catch {
            sync[id] = Task.isCancelled ? nil : .failed(error.localizedDescription)
        }
    }

    /// Take a found story's ticked parts. Its desk, pull quote and place on the pages stay.
    @MainActor
    func apply(_ id: Article.ID) async {
        guard case .found(let story, let differs, _, _)? = sync[id], let a = article(id) else { return }
        let wanted = Set(differs.keys).intersection(syncParts[id] ?? SyncPart.usual)
        guard !wanted.isEmpty else { return }
        if let o = story.origin, !Newsroom.shared.mayOpen(o) { return }
        sync[id] = .updating
        var note: String?
        var added: [Photo] = []
        if wanted.contains(.photos) {
            let pictures = await PolyWeb.pictures(Self.matched(a.photos, story.photos).new, into: Self.mediaDir, keeping: [])
            added = pictures.photos
            note = PolyWeb.report(pictures.missed, of: story.photos.count)
        }
        guard let i = issue.articles.firstIndex(where: { $0.id == id }) else { sync[id] = nil; return }
        var b = issue.articles[i]
        if wanted.contains(.headline) { b.headline = story.headline }
        if wanted.contains(.kicker) { b.kicker = story.kicker }
        if wanted.contains(.author) { b.author = story.author }
        if wanted.contains(.authorTitle) { b.authorTitle = story.authorTitle }
        if wanted.contains(.text) { b.body = story.body }
        if wanted.contains(.captions) {
            for (p, w) in Self.matched(b.photos, story.photos).pairs {
                guard let k = b.photos.firstIndex(where: { $0.id == p.id }) else { continue }
                if !w.caption.isEmpty { b.photos[k].caption = w.caption }
                if !w.credit.isEmpty { b.photos[k].credit = w.credit }
            }
        }
        b.photos += added
        if b != issue.articles[i] {
            let was = issue.articles[i]
            b.updated = max(Date(), was.updated.addingTimeInterval(1))       // later than it was, to the second, or an undo couldn't be told from it
            issue.articles[i] = b
            reflowArt(for: was, now: b)
            tie(b, to: story, newer: true)
        }
        sync[id] = .found(story: story, differs: Self.differences(b, story), applied: wanted, note: note)
    }

    /// One story, from its row: look it up and take its ticked parts.
    func syncStory(_ id: Article.ID) {
        Task { @MainActor in
            let before = issue.articles
            await check(id)
            await apply(id)
            if issue.articles != before { registerArticlesUndo(before, issue.articles, "Sync Story"); scheduleSave() }
        }
    }

    /// Tie a story to its page on the website by hand (when its headline there is different), then look it up.
    func linkStoryPrompt(_ id: Article.ID) {
        let alert = NSAlert()
        alert.messageText = "Link to a Story"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        field.placeholderString = "https://poly.rpi.edu/news/2026/10/…"
        if let clip = NSPasteboard.general.string(forType: .string), PolyWeb.slug(in: clip) != nil {
            field.stringValue = clip.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let a = article(id) { field.stringValue = a.source }
        alert.accessoryView = field
        alert.addButton(withTitle: "Link")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn, let i = issue.articles.firstIndex(where: { $0.id == id }) else { return }
        guard PolyWeb.slug(in: field.stringValue) != nil else { NSSound.beep(); return }
        issue.articles[i].source = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        scheduleSave()
        Task { @MainActor in await check(id) }
    }

    /// A story found in the search.
    func add(_ e: WebEntry) {
        if let room = e.room { addFromNewsroom(room.id) } else { addFromLink(e.page.absoluteString) }
    }

    // MARK: the clipboard

    /// What's on the clipboard that could come into the issue: a story in the Google Docs paste format (or any
    /// story's text), or a link to one on the website. Read when the window comes forward, not continuously.
    func readClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != clipboardSeen else { return }
        clipboardSeen = pb.changeCount
        if PolyWeb.enabled, let s = pb.string(forType: .string), !s.contains("\n"), let slug = PolyWeb.slug(in: s) {
            clipboard = issue.articles.contains { PolyWeb.slug(in: $0.source) == slug } ? nil : .link(s.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if let a = SmartPaste.article(staff: staff, desk: currentDesk), !a.plainHeadline.isEmpty, a.wordCount >= 40,
                  !issue.articles.contains(where: { $0.headline == a.headline && $0.body == a.body }) {
            clipboard = .story(a)
        } else {
            clipboard = nil
        }
    }

    /// Bring in what `readClipboard` found.
    func addFromClipboard() {
        switch clipboard {
        case .story(let a)?:
            issue.articles.append(a)
            selection = a.id
            scheduleSave()
        case .link(let link)?:
            addFromLink(link)
        case nil: break
        }
        clipboard = nil
    }
}

/// A story waiting on the clipboard.
enum ClipboardFind {
    case story(Article)
    case link(String)
}
