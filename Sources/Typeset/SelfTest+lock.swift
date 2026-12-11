import AppKit

/// Locked pages: Shuffle Paper, Shuffle Page and Clear All Pages leave them as they are, with every block of
/// their stories on the other pages; nothing on them can be picked up or changed; placed ads keep their pages.
extension SelfTest {
    @MainActor
    static func lockChecks(_ check: (String, Bool, String) -> Void) {
        guard let seed = Bundle.main.url(forResource: "seed-issue", withExtension: "json").flatMap({ IssueStore.load(from: $0) }) else { return }
        let s = IssueStore()
        s.issue = seed
        s.issue.layout = nil
        s.undoManager = UndoManager()
        s.generate()
        guard let first = s.issue.layout, first.pages.count >= 3 else { check("lock: the seed paper has three pages", false, ""); return }

        /// Where each block's text starts and ends, by block.
        func runs(_ page: Int) -> [StoryBlock.ID: [Int]] {
            (s.composedPages[safe: page]?.blockResults ?? [:]).mapValues { [$0.start, $0.end] }
        }
        func blocks(of stories: Set<Article.ID>) -> [[StoryBlock]] {
            s.issue.layout!.pages.map { $0.stories.filter { stories.contains($0.article) } }
        }

        // 1. a locked inside page through six shuffles of the paper
        s.setLocked(true, page: 1)
        let locked = s.issue.layout!.pages[1]
        let pinned = s.issue.layout!.pinnedStories
        let pinnedBlocks = blocks(of: pinned)
        let text = runs(1)
        var same = true, sameBlocks = true, sameText = true, allPlaced = true, once = true
        for _ in 0..<6 {
            s.generate()
            let l = s.issue.layout!
            if l.pages[safe: 1] != locked { same = false }
            if blocks(of: pinned).prefix(pinnedBlocks.count).map({ Set($0) }) != pinnedBlocks.map({ Set($0) }) { sameBlocks = false }
            if runs(1) != text { sameText = false }
            let placed = l.pages.flatMap { $0.stories.map(\.article) }
            for a in s.issue.articles where a.body.contains(where: { !$0.trimmed.isEmpty }) && !placed.contains(a.id) { allPlaced = false }
            // a story that isn't pinned starts once: no second first block
            for p in l.pages where !p.locked {
                let own = p.stories.filter { !pinned.contains($0.article) }
                if Set(own.map(\.article)).count != own.count { once = false }
            }
        }
        check("lock: a locked page is the same after six shuffles of the paper", same && locked.locked, "\(locked.stories.count) stories")
        check("  every block of its stories stays where it was on the other pages", sameBlocks, "\(pinned.count) stories pinned")
        check("  its text runs as it did, line for line", sameText && !text.isEmpty, "")
        check("  every other story is still in the paper, once on a page", allPlaced && once, "")

        // 2. the page can't be shuffled, cleared, removed or filled, and nothing on it is picked up
        do {
            let before = s.issue.layout
            s.shufflePage(1); s.clearPage(1); s.removePage(1); s.fillHoles(on: 1)
            if let b = locked.stories.first {
                s.edit("Move") { s.setBlockFrame(b.id, page: 1, frame: b.frame.rect.offsetBy(dx: 0, dy: 40)) }
                s.removeBlock(b.id)
            }
            check("lock: Shuffle Page, Clear Page, Remove Page, a move and a removal all leave it alone", s.issue.layout == before, "")
            check("  nothing on it answers the pointer", s.hitItems(on: 1).isEmpty && !s.hitItems(on: 0).isEmpty, "")
            let story = s.issue.articles.first { !pinned.contains($0.id) }
            check("  nothing is dropped onto it", story.map { !s.place(.story($0.id), on: 1) && s.frame(for: .story($0.id), on: 1, at: CGPoint(x: 100, y: 300)) == nil } ?? false, "")
            check("  and the paper is unchanged by the tries", s.issue.layout == before, "")
        }

        // 3. the front page and an inside page locked together; Clear All Pages
        do {
            s.setLocked(true, page: 0)
            let front = s.issue.layout!.pages[0], inside = s.issue.layout!.pages[1]
            let pinned = s.issue.layout!.pinnedStories
            let kept = blocks(of: pinned)
            for _ in 0..<3 { s.generate() }
            check("lock: the front page and an inside page both stay through a shuffle",
                  s.issue.layout!.pages[0] == front && s.issue.layout!.pages[1] == inside, "")
            check("  with their stories' other blocks", blocks(of: pinned).prefix(kept.count).map { Set($0) } == kept.map { Set($0) }, "")
            s.clearPages()
            let l = s.issue.layout!
            check("lock: Clear All Pages keeps the locked pages and their stories' blocks",
                  l.pages[0] == front && l.pages[1] == inside && blocks(of: pinned).prefix(kept.count).map { Set($0) } == kept.map { Set($0) }
                  && l.pages.enumerated().allSatisfy { i, p in p.locked || p.stories.allSatisfy { pinned.contains($0.article) } }, "")
            s.undoManager?.undo()
            s.setAllLocked(false)
            check("lock: Unlock All Pages unlocks them", !(s.issue.layout?.hasLockedPages ?? true), "")
        }

        // 4. a locked page survives a save and a reopen; a file from before locks reads as unlocked
        do {
            s.setLocked(true, page: 2)
            let data = try? IssueStore.encoder().encode(s.issue)
            let back = data.flatMap { try? IssueStore.decoder().decode(Issue.self, from: $0) }
            check("lock: the lock is saved with the issue", back?.layout?.pages[safe: 2]?.locked == true && back?.layout?.pages[safe: 1]?.locked == false, "")
            s.setLocked(false, page: 2)
            let text = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let plain = (try? IssueStore.encoder().encode(s.issue)).map { String(decoding: $0, as: UTF8.self) } ?? "locked"
            check("  and an unlocked page writes nothing new to the file", text.contains("\"locked\"") && !plain.contains("\"locked\""), "")
        }

        // 5. an ad placed on a page is still there, where it was, after the paper is shuffled
        if let picture = s.issue.articles.lazy.compactMap({ $0.photos.first?.path }).first {
            var ad = Extra(kind: .ad, path: picture, title: "Selftest ad")
            ad.columns = 2
            s.issue.extras.append(ad)
            let id = s.placeExtra(ad.id, on: 2)
            let was = s.issue.layout!.pages[2].insets.first { $0.id == id }
            var stays = was != nil, clear = true
            for _ in 0..<4 {
                s.generate()
                let p = s.issue.layout!.pages[safe: 2]
                if p?.insets.first(where: { $0.extra == ad.id })?.frame != was?.frame { stays = false }
                // no story's own picture or pull quote lands on it
                if let r = was?.frame.rect, p?.insets.contains(where: { $0.extra == nil && $0.frame.rect.intersects(r) }) == true { clear = false }
            }
            check("ads: a placed ad keeps its page and its place through four shuffles", stays, "")
            check("  and no picture or pull quote is planned over it", clear, "")
            s.removeExtra(ad.id)
        }
    }
}
