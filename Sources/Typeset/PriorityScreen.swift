import SwiftUI

/// Step one, Setup: the issue manager down the side (IssueManager.swift), and beside it the issue's stories,
/// checked against Newsroom and dragged into order of importance. A table: a story to
/// a row, a part of it (headline, byline, text, photos…) to a column, a box to tick where the two meet. Sync takes
/// the ticked parts. Stories come in here too: from Newsroom and the website by one search, from the clipboard, or new.
struct PriorityScreen: View {
    @Environment(IssueStore.self) private var store
    @State private var selection: Set<Article.ID> = []
    /// Where the table and its first row lie across the window, so the column titles sit exactly over the columns.
    @State private var tableSpan: [CGFloat] = []
    @State private var rowSpan: [CGFloat] = []

    enum Col {
        static let tick: CGFloat = 30, rank: CGFloat = 40, part: CGFloat = 62, status: CGFloat = 132, badge: CGFloat = 104
        static let rowInsets = EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
    }

    var body: some View {
        SidebarSplit(name: "sidebar", ideal: 280, range: 220...400) {
            IssueManager()
        } detail: {
            VStack(spacing: 0) {
                header
                AddStoriesBar()
                if store.issue.articles.isEmpty {
                    ContentUnavailableView { Label("No Stories Yet", systemImage: "newspaper") }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    table
                }
            }
            .background(Theme.ground)
        }
        .id(store.layoutResets)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .onAppear {
            store.readClipboard()
            follow()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            withAnimation(.snappy) { store.readClipboard() }
            follow()
        }
    }

    /// The stories there are, and how this issue's stand in Newsroom.
    private func follow() {
        Task {
            await WebIndex.shared.refresh()
            try? await Newsroom.shared.follow(store.issue.articles)
        }
    }

    private var table: some View {
        let placements = store.placements
        // the column titles are the table's own row above the list, not a list header: nothing of the system's
        // behind them, and they stay put while the stories scroll
        let margin = Col.rowInsets.leading + 7                  // the list's own margin, until a row has been measured
        let measured = tableSpan.count == 2 && rowSpan.count == 2
        return VStack(spacing: 0) {
            SyncColumnHeader()
                .padding(.leading, measured ? max(0, rowSpan[0] - tableSpan[0]) : margin)
                .padding(.trailing, measured ? max(0, tableSpan[1] - rowSpan[1]) : margin)
                .overlay(alignment: .bottom) { Hairline() }
            List(selection: $selection) {
                ForEach(Array(store.issue.articles.enumerated()), id: \.element.id) { i, a in
                    SyncRow(rank: i + 1, article: a, placement: placements[a.id] ?? .inside)
                        .onGeometryChange(for: [CGFloat].self) { g in
                            let f = g.frame(in: .global)
                            return [f.minX.rounded(), f.maxX.rounded()]
                        } action: { if i == 0 { rowSpan = $0 } }
                        .tag(a.id)
                        .listRowInsets(Col.rowInsets)
                        .listRowSeparatorTint(Theme.ink.opacity(0.12))
                        .contextMenu { rowMenu(a, at: i) }
                }
                .onMove { from, to in
                    withAnimation(.snappy) { store.issue.articles.move(fromOffsets: from, toOffset: to) }
                    store.scheduleSave()
                }
            }
            .listStyle(.plain)
            .alternatingRowBackgrounds(.disabled)
            .scrollContentBackground(.hidden)
            .animation(.snappy, value: store.issue.articles.map(\.id))
        }
        .onGeometryChange(for: [CGFloat].self) { g in
            let f = g.frame(in: .global)
            return [f.minX.rounded(), f.maxX.rounded()]
        } action: { tableSpan = $0 }
        .frame(maxWidth: 1180)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func rowMenu(_ a: Article, at i: Int) -> some View {
        if PolyWeb.enabled || Newsroom.ready {
            Button("Sync This Story") { store.syncStory(a.id) }.disabled(store.sync[a.id]?.isBusy == true)
            Button("Check This Story") { Task { await store.check(a.id) } }.disabled(store.sync[a.id]?.isBusy == true)
            if let p = Newsroom.shared.story(for: a, file: store.cloudFile), let url = Newsroom.address(p) { Button("Open in Newsroom") { NSWorkspace.shared.open(url) } }
            if let url = URL(string: a.source), !a.source.isEmpty { Button("Open on Website") { NSWorkspace.shared.open(url) } }
            Button(a.source.isEmpty ? "Link to a Story…" : "Change Its Link…") { store.linkStoryPrompt(a.id) }
            Divider()
        }
        Button("Edit Story") { store.editStory(a.id) }
        Divider()
        Button("Move to Top") { move(a.id, to: 0) }
        Button("Move Up") { move(a.id, by: -1) }.disabled(i == 0)
        Button("Move Down") { move(a.id, by: 1) }.disabled(i == store.issue.articles.count - 1)
        Button("Move to Bottom") { move(a.id, to: store.issue.articles.count - 1) }
        Divider()
        Button("Delete", role: .destructive) { withAnimation(.snappy) { store.delete(a.id) } }
    }

    private var header: some View {
        let c = store.syncCounts
        return HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("Sync & Priority")
                .font(.system(size: 26, weight: .bold))
            Spacer()
            // the run as it goes, then what it found
            Group {
                if store.syncing {
                    HStack(spacing: 7) {
                        ProgressView(value: Double(c.done), total: Double(max(1, c.total))).frame(width: 120).tint(Theme.ink)
                        Text("\(c.done) of \(c.total)").monospacedDigit().contentTransition(.numericText())
                    }
                    .foregroundStyle(.secondary)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
                } else if c.done > 0 {
                    HStack(spacing: 12) {
                        if c.synced > 0 { Label("\(c.synced) synced", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                        if c.differ > 0 { Label("\(c.differ) differ", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.orange) }
                        if c.missing > 0 { Label("\(c.missing) not found", systemImage: "questionmark.circle").foregroundStyle(.secondary) }
                        if c.synced == 0, c.differ == 0, c.missing == 0 { Label("All up to date", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    }
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
            }
            .animation(.snappy, value: store.syncing)
            .animation(.snappy, value: c.done)
        }
        .font(.callout)
        .frame(maxWidth: 1160, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.top, 24)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        BottomBar { HStack(spacing: 14) {
            let count = store.placements.values.filter { $0 != .skipped }.count
            Text("\(count) stories · \(store.totalWords.formatted()) words")
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        }
    }

    private func move(_ id: Article.ID, by delta: Int) {
        guard let i = store.issue.articles.firstIndex(where: { $0.id == id }) else { return }
        move(id, to: i + delta)
    }

    private func move(_ id: Article.ID, to target: Int) {
        guard let i = store.issue.articles.firstIndex(where: { $0.id == id }) else { return }
        let t = target.clamped(0, store.issue.articles.count - 1)
        withAnimation(.snappy) {
            let a = store.issue.articles.remove(at: i)
            store.issue.articles.insert(a, at: t)
        }
        store.scheduleSave()
    }
}

/// A box to tick: on, off, or (for a row or column of boxes that don't agree) in between.
struct TickBox: View {
    static let side: CGFloat = 16
    let state: Bool?
    var size: CGFloat = TickBox.side
    let action: (Bool) -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        Button { withAnimation(.snappy(duration: 0.18)) { action(state != true) } } label: {
            ZStack {
                shape.fill(state == false ? Color.clear : Theme.ink)
                shape.strokeBorder(Color.primary.opacity(state == false ? (hovering ? 0.7 : 0.35) : 0), lineWidth: 1.2)
                Image(systemName: state == nil ? "minus" : "checkmark")
                    .font(.system(size: size * 0.62, weight: .heavy))
                    .foregroundStyle(Theme.onInk)
                    .scaleEffect(state == false ? 0.3 : 1)
                    .opacity(state == false ? 0 : 1)
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle().inset(by: -5))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(state == true ? .isSelected : [])
    }
}

/// The table's column titles, each with the box that ticks its whole column; the first box ticks everything.
struct SyncColumnHeader: View {
    @Environment(IssueStore.self) private var store
    typealias Col = PriorityScreen.Col

    var body: some View {
        // every box is one size and they sit on one line: the titles above it, the other columns' titles on it
        HStack(alignment: .bottom, spacing: 0) {
            TickBox(state: store.allTicks()) { store.setSyncAll($0) }
                .frame(width: Col.tick, alignment: .leading)
                .help("Every part of every story")
            Text("Story").frame(maxWidth: .infinity, minHeight: TickBox.side, alignment: .leading).padding(.leading, Col.rank)
            ForEach(SyncPart.allCases) { part in
                VStack(spacing: 6) {
                    Text(part.title)
                    TickBox(state: store.columnTicks(part)) { store.setSync($0, part: part) }
                }
                .frame(width: Col.part)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(part.title), every story")
            }
            Text("Sync").frame(width: Col.status, height: TickBox.side, alignment: .leading).padding(.leading, 10)
            Text("Runs").frame(width: Col.badge, height: TickBox.side, alignment: .trailing)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(Theme.ink.opacity(0.6))
        .lineLimit(1)
        .padding(.top, 4)
        .padding(.bottom, 9)
    }
}

/// One story: the box for its whole row, its rank and headline, a box for each part, and where it stands.
struct SyncRow: View {
    @Environment(IssueStore.self) private var store
    typealias Col = PriorityScreen.Col
    let rank: Int
    let article: Article
    let placement: IssueStore.Placement

    var body: some View {
        let state = store.sync[article.id]
        HStack(spacing: 0) {
            VStack(spacing: 3) {
                TickBox(state: store.rowTicks(article.id)) { store.setSync($0, story: article.id) }
                Text(" ").font(SyncCell.noteFont)                 // as tall as a part's box and the note under it
            }
            .frame(width: Col.tick, alignment: .leading)
            Text("\(rank)")
                .font(Theme.headline(24))
                .monospacedDigit()
                .foregroundStyle(placement == .frontLead || placement == .front ? .primary : .secondary)
                .frame(width: Col.rank - 10, alignment: .trailing)
                .padding(.trailing, 10)
                .contentTransition(.numericText())
            VStack(alignment: .leading, spacing: 3) {
                Text(article.plainHeadline.isEmpty ? "Untitled story" : article.plainHeadline)
                    .font(Theme.headline(17))
                    .foregroundStyle(placement == .skipped ? .secondary : .primary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Image(systemName: article.desk.symbol)
                    Text(article.desk.rawValue)
                    Text("·")
                    Text(article.author.isEmpty ? "No byline" : Markup.plain(article.author))
                    Text("·")
                    Text("\(article.wordCount) words").contentTransition(.numericText())
                    if !article.photos.isEmpty {
                        Text("·")
                        Image(systemName: "photo")
                        Text("\(article.photos.count)").contentTransition(.numericText())
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(SyncPart.allCases) { part in
                SyncCell(on: store.syncs(article.id, part), differs: state?.differs[part], applied: state?.applied.contains(part) ?? false,
                         found: { if case .found = state { true } else { false } }()) { store.setSync($0, article.id, part) }
                    .frame(width: Col.part)
            }
            SyncStatus(state: state, newer: store.isNewer(article))
                .frame(width: Col.status, alignment: .leading)
                .padding(.leading, 10)
            PlacementBadge(placement: placement)
                .frame(width: Col.badge, alignment: .trailing)
        }
        .padding(.vertical, 8)
        .animation(.snappy, value: state?.differs.count)
    }
}

/// Where a story and one of its parts meet: the box, and under it what the website has there once it's been
/// looked up ("+42 words" in orange where it differs, a green tick where it was just taken).
struct SyncCell: View {
    let on: Bool
    let differs: String?
    let applied: Bool
    let found: Bool
    let action: (Bool) -> Void
    static let noteFont = Font.system(size: 9.5, weight: .medium)

    var body: some View {
        VStack(spacing: 3) {
            TickBox(state: on, action: action)
            Group {
                if applied {
                    Label("synced", systemImage: "checkmark").labelStyle(.titleOnly).foregroundStyle(.green)
                } else if let differs {
                    Text(differs).foregroundStyle(.orange)
                } else if found {
                    Text("same").foregroundStyle(.tertiary)
                } else {
                    Text(" ")
                }
            }
            .font(Self.noteFont)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
        }
    }
}

/// Where a story stands against Newsroom or the website.
struct SyncStatus: View {
    let state: SyncState?
    /// Written on in Newsroom since its words came in.
    var newer = false

    var body: some View {
        HStack(spacing: 6) {
            switch state {
            case nil:
                if newer {
                    Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
                    Text("Newer words").foregroundStyle(.orange)
                }
            case .waiting:
                Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
            case .checking:
                ProgressView().controlSize(.small)
                Text("Looking it up").foregroundStyle(.secondary)
            case .updating:
                ProgressView().controlSize(.small)
                Text("Syncing").foregroundStyle(.secondary)
            case .missing:
                Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                Text("Not found").foregroundStyle(.secondary)
            case .failed(let why):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text("Couldn't check").foregroundStyle(.red).help(why)
            case .found(_, let differs, let applied, let note):
                if let note {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    Text("Synced, short").foregroundStyle(.orange).help(note)
                } else if !applied.isEmpty {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(differs.isEmpty ? "Synced" : "Synced, \(differs.count) left").foregroundStyle(.secondary)
                } else if differs.isEmpty {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Up to date").foregroundStyle(.secondary)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
                    Text(differs.count == 1 ? "1 part differs" : "\(differs.count) parts differ").foregroundStyle(.orange)
                }
            }
        }
        .font(.callout)
        .lineLimit(1)
        .transition(.opacity)
        .id(label)
    }

    /// A word for the state, so a change of state is a change of view (and fades).
    private var label: String {
        switch state {
        case nil: "none"; case .waiting: "waiting"; case .checking: "checking"; case .updating: "updating"
        case .missing: "missing"; case .failed: "failed"
        case .found(_, let d, let a, let n): "found\(d.count)\(a.count)\(n == nil)"
        }
    }
}

/// Where stories come into the issue: whatever story or link is on the clipboard, Newsroom's and the website's stories
/// (the newest as soon as the search is clicked, searched as you type, the headline first), a paste, or a blank one.
struct AddStoriesBar: View {
    @Environment(IssueStore.self) private var store
    @State private var query = ""
    @FocusState private var searching: Bool
    /// The search was clicked, so the newest stories are under it. Not on focus alone: the window gives the field that
    /// by itself each time the step opens.
    @State private var browsing = false
    private var index: WebIndex { WebIndex.shared }

    var body: some View {
        let results = query.trimmed.isEmpty && !browsing ? [] : index.search(query, limit: 8)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if PolyWeb.enabled || Newsroom.ready { searchField }
                Button { withAnimation(.snappy) { store.pasteArticle() } } label: {
                    Label("Paste Article", systemImage: "doc.on.clipboard")
                }
                .quiet()
                .help("Paste a story copied from Google Docs (⇧⌘V)")
                Button { store.newArticle() } label: { Label("New Article", systemImage: "square.and.pencil") }
                    .quiet()
                if let work = store.webWork {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text(work).foregroundStyle(.secondary) }
                        .transition(.opacity)
                }
            }
            if let find = store.clipboard { ClipboardCard(find: find).transition(.opacity) }
            if !results.isEmpty {
                VStack(spacing: 0) {
                    ForEach(results) { e in
                        WebResultRow(entry: e) { query = ""; stopBrowsing() }
                            .transition(.opacity)
                        if e.id != results.last?.id { Divider().padding(.leading, 12) }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.ground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))       // what changes, changes inside the box
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                .transition(.opacity)
            } else if !query.trimmed.isEmpty, !index.loading {
                Text("No story fits “\(query.trimmed)”")
                    .font(.callout).foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.18), value: results.map(\.id))
        .animation(.snappy, value: store.clipboard == nil)
        .background(ClickWatch { if !$0 { browsing = false } })
        .frame(maxWidth: 1160, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
    }

    private func stopBrowsing() {
        browsing = false
        searching = false
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search stories", text: $query)
                .textFieldStyle(.plain)
                .focused($searching)
                .onExitCommand { query = ""; stopBrowsing() }
                .onSubmit {
                    if let first = index.search(query, limit: 1).first, !query.trimmed.isEmpty {
                        store.add(first); query = ""; stopBrowsing()
                    }
                }
            if index.loading {
                ProgressView().controlSize(.small)
            } else if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear Search")
            } else {
                Text("\(index.entries.count)").monospacedDigit().foregroundStyle(.tertiary).contentTransition(.numericText())
                    .help(Newsroom.shared.problem ?? index.problem ?? "")
                Button { Task { await index.refresh(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("Read the Stories Again")
            }
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .overlay(Capsule().strokeBorder(Theme.ink.opacity(searching ? 0.9 : 0.28), lineWidth: 1))
        .background(ClickWatch { if $0 { browsing = true } })
        .frame(maxWidth: 460)
        .animation(.snappy(duration: 0.15), value: searching)
    }
}

/// Behind a view: says of every click in the window whether it was on that view. The click goes on to what it was for.
struct ClickWatch: NSViewRepresentable {
    let clicked: (Bool) -> Void
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { view.clicked = clicked }
    static func dismantleNSView(_ view: Watcher, coordinator: ()) { view.stop() }

    final class Watcher: NSView {
        var clicked: (Bool) -> Void = { _ in }
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
                if let self, e.window === self.window { self.clicked(self.bounds.contains(self.convert(e.locationInWindow, from: nil))) }
                return e
            }
        }
        func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// One story in the search results.
struct WebResultRow: View {
    @Environment(IssueStore.self) private var store
    let entry: WebEntry
    let added: () -> Void
    @State private var hovering = false

    var body: some View {
        let here = store.issue.articles.contains { a in
            if let room = entry.room { return Newsroom.shared.story(for: a, file: store.cloudFile) == room.id }
            return PolyWeb.slug(in: a.source) == entry.slug
        }
        Button {
            guard !here else { return }
            store.add(entry)
            added()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.title).font(Theme.headline(15)).lineLimit(1)
                        if entry.room?.private == true { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Private") }
                    }
                    HStack(spacing: 6) {
                        Text(entry.section.isEmpty ? "No section" : entry.section.capitalized)
                        if let r = entry.room, r.status != "Published" { Text("·"); Text(r.status) }
                        if !entry.kicker.isEmpty { Text("·"); Text(entry.kicker) }
                        if entry.room?.status ?? "Published" == "Published", let d = entry.date { Text("·"); Text(d.formatted(date: .abbreviated, time: .omitted)) }
                        Text("·"); Text("\(entry.words) words")
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if here {
                    Label("In the issue", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                } else {
                    Image(systemName: "plus.circle.fill").font(.title3).opacity(hovering ? 1 : 0.35)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color.primary.opacity(hovering && !here ? 0.06 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.12), value: hovering)
    }
}

/// The story or link that's on the clipboard, ready to come in.
struct ClipboardCard: View {
    @Environment(IssueStore.self) private var store
    let find: ClipboardFind

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.on.clipboard.fill").font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                switch find {
                case .story(let a):
                    Text(a.plainHeadline).font(Theme.headline(15)).lineLimit(1)
                    Text("On the clipboard · \(a.desk.rawValue) · \(a.author.isEmpty ? "No byline" : Markup.plain(a.author)) · \(a.wordCount) words")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                case .link(let link):
                    Text(link).font(.callout).lineLimit(1).truncationMode(.middle)
                    Text("On the clipboard").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button("Add to the Issue") { withAnimation(.snappy) { store.addFromClipboard() } }
                .prominent()
                .keyboardShortcut(.defaultAction)
            Button { withAnimation(.snappy) { store.clipboard = nil } } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.ground))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
    }
}

struct PlacementBadge: View {
    let placement: IssueStore.Placement

    var body: some View {
        let (title, filled): (String, Bool) = {
            switch placement {
            case .frontLead: ("Front · Lead", true)
            case .front: ("Front Page", true)
            case .inside: ("Inside", false)
            case .skipped: ("No Text — Skipped", false)
            }
        }()
        let front = placement == .frontLead || placement == .front
        Text(title)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .foregroundStyle(front ? AnyShapeStyle(Theme.onInk) : AnyShapeStyle(Color.secondary))
            .background {
                // the front page's stories: a solid tile, the lead's the stronger
                if filled { Capsule().fill(Theme.ink.opacity(placement == .frontLead ? 1 : 0.7)) }
                else { Capsule().strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1) }
            }
            .fixedSize()
    }
}
