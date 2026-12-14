import SwiftUI

/// The window: three steps — gather the stories, rank them, then the generated pages.
struct ContentView: View {
    @Environment(IssueStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let stage: Stage = store.isEditingTemplate ? .pages : store.issue.stage
        // one step slides off as the next slides on, the way the tile in the switcher goes: `StepSlide` does it
        // with pictures of the two, so the steps themselves change at once
        // a hairline under the bar across the top, and the steps start below it: with nothing between them and
        // the bar, the lists down the sides ran up under it and their first rows were hidden
        VStack(spacing: 0) {
            Hairline()
            ZStack {
                switch stage {
                case .stories: StoriesView()
                case .priority: PriorityScreen()
                case .pages: PagesScreen()
                }
            }
            .overlay { StepSlideHost(stage: stage) }           // takes clicks only while a picture stands in for a step (SlideView.hitTest)
            .clipped()
        }
        .overlay { if Splash.shared.showing { SplashView(splash: Splash.shared) } }
        .toolbar(Splash.shared.showing ? .hidden : .visible, for: .windowToolbar)
        .toolbarBackground(Theme.ground, for: .windowToolbar)          // the bar across the top is black, as the window is
        .toolbarBackground(.visible, for: .windowToolbar)
        .onAppear { store.undoManager = undoManager; CloudSync.shared.begin(store: store) }           // undo works on every step, not only Compose
        .onChange(of: undoManager) { _, u in store.undoManager = u }
        .navigationTitle(store.documentTitle)
        .background(DocumentWindowState(url: store.fileURL, edited: store.isEdited, bare: Splash.shared.showing))
        .navigationSubtitle((store.isEdited ? "Edited · " : "") + subtitle)
        .toolbar { toolbar }
        .alert("Couldn't open the saved issue", isPresented: Binding(get: { store.loadProblem != nil }, set: { if !$0 { store.loadProblem = nil } })) {
            Button("OK") { store.loadProblem = nil }
        } message: {
            Text(store.loadProblem ?? "")
        }
        .onAppear {
            // once, as the app opens: a window opened later (after setup, say) is just a window
            guard !Setup.shared.launchHandled else { return }
            Setup.shared.launchHandled = true
            guard Setup.shared.shouldOpenOnLaunch else { return }
            openWindow(id: "setup")
            DispatchQueue.main.async {
                NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix("main") ?? false }.forEach { $0.close() }
            }
        }
    }

    private var subtitle: String {
        if store.isEditingTemplate { return "Template · \(store.issue.layout?.pages.count ?? 0) pages" }
        if store.issue.stage == .pages, let l = store.issue.layout {
            return "\(l.pages.count) pages · \(l.columns) columns · \(Int(l.charsPerLine.rounded())) characters per line"
        }
        let f = DateFormatter(); f.dateFormat = "MMMM d, yyyy"
        return "Vol. \(store.issue.volume) · Ed. \(store.issue.edition) · \(f.string(from: store.issue.date))"
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if store.isEditingTemplate {
            TemplateToolbar()                                     // the template editor has no Content or Priority step
        } else {
        ToolbarItem(placement: .navigation) { SidebarToggle() }
        ToolbarItem(placement: .navigation) { MissingFontsButton() }
        ToolbarItem(placement: .navigation) { PeerFaces() }
        ToolbarItem(placement: .principal) {
            StepSwitcher(selection: store.issue.stage) { store.go(to: $0) }
            .frame(width: 400)
        }
        // the step's actions sit at the window's right edge, the switcher in the middle of what's left
        if #available(macOS 26.0, *) { ToolbarSpacer(.flexible) }
        switch store.issue.stage {
        case .stories: StoriesToolbar()
        case .priority: PriorityToolbar()
        case .pages: PagesToolbar()
        }
        }
    }
}

struct StoriesToolbar: ToolbarContent {
    @Environment(IssueStore.self) private var store
    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) { AddStoryMenu() }
        ToolbarItem(placement: .primaryAction) {
            Button { store.advance() } label: {
                Label("Compose", systemImage: "newspaper").labelStyle(.titleAndIcon)
            }
            .prominent()
            .help("Lay the paper out (⌘↩)")
        }
    }
}

/// Every way a story or an ad comes into the issue, under one button.
struct AddStoryMenu: View {
    @Environment(IssueStore.self) private var store
    var body: some View {
        Menu {
            Button { store.newArticle() } label: { Label("New Article", systemImage: "square.and.pencil") }
            Button { store.pasteArticle() } label: { Label("Paste Article", systemImage: "doc.on.clipboard") }
            if PolyWeb.enabled {
                Button { store.addFromLinkPrompt() } label: { Label("Add from a Poly Link…", systemImage: "link") }
                    .disabled(store.webWork != nil)
            }
            Divider()
            ForEach(Extra.Kind.allCases) { k in
                Button { store.addExtras(k) } label: { Label("\(k.rawValue)…", systemImage: k.symbol) }
            }
        } label: {
            Label("Add Story", systemImage: "plus").labelStyle(.titleAndIcon)
        }
        .quietMenu()
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Add a story, an ad, an image or a graphic")
    }
}

/// The window's two panes: a sidebar the app keeps itself and whatever is beside it. The sidebar is as wide as it
/// was last dragged (Setup and Edit have one width between them, Compose its own), and Reset Layout puts it back. It's shown or hidden
/// by the window's own button, so it can't be dragged shut and lost.
struct SidebarSplit<Sidebar: View, Detail: View>: View {
    @Environment(IssueStore.self) private var store
    let name: String
    let ideal: CGFloat
    let range: ClosedRange<CGFloat>
    @ViewBuilder var sidebar: Sidebar
    @ViewBuilder var detail: Detail
    @State private var dragFrom: CGFloat?

    var body: some View {
        let width = (store.sidebarWidths[name] ?? ideal).clamped(range.lowerBound, range.upperBound)
        HStack(spacing: 0) {
            if store.showSidebar {
                sidebar
                    .frame(width: width)
                    .scrollContentBackground(.hidden)
                    .background(Theme.ground)
                    .transition(.move(edge: .leading))
                Divider()
                    .overlay {
                        // the edge to drag: wider than the hairline it sits on
                        Color.clear.frame(width: 9).contentShape(Rectangle())
                            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { g in
                                    let from = dragFrom ?? width
                                    dragFrom = from
                                    store.sidebarWidths[name] = (from + g.translation.width).clamped(range.lowerBound, range.upperBound)
                                }
                                .onEnded { _ in dragFrom = nil })
                    }
                    .zIndex(1)
            }
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipped()
    }
}

/// Shows or hides the sidebar. The window's own button, so it's there whether the sidebar is or not.
struct SidebarToggle: View {
    @Environment(IssueStore.self) private var store
    var body: some View {
        Button { withAnimation(.snappy) { store.showSidebar.toggle() } } label: {
            Label(store.showSidebar ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.leading")
        }
        .help(store.showSidebar ? "Hide the sidebar (⌃⌘S)" : "Show the sidebar (⌃⌘S)")
    }
}

struct PriorityToolbar: ToolbarContent {
    @Environment(IssueStore.self) private var store
    var body: some ToolbarContent {
        if PolyWeb.enabled || Newsroom.ready {
            ToolbarItemGroup(placement: .primaryAction) {
                if store.syncing {
                    Button { store.stopSync() } label: {
                        Label("Stop", systemImage: "stop.fill").labelStyle(.titleAndIcon)
                    }
                    .quiet()
                } else {
                    Button { store.syncStories(apply: false) } label: {
                        Label("Check", systemImage: "eye").labelStyle(.titleAndIcon)
                    }
                    .quiet()
                    .disabled(store.issue.articles.isEmpty)
                    .help("Check every story")
                    Button { store.syncStories(apply: true) } label: {
                        Label("Sync", systemImage: "arrow.triangle.2.circlepath").labelStyle(.titleAndIcon)
                    }
                    .prominent()
                    .disabled(store.issue.articles.isEmpty || store.allTicks() == false)
                    .help("Sync (⇧⌘U)")
                }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { store.advance() } label: {
                Label("Edit", systemImage: "square.and.pencil").labelStyle(.titleAndIcon)
            }
            .quiet()
            .help("Edit the stories (⌘↩)")
        }
    }
}

struct PagesToolbar: ToolbarContent {
    @Environment(IssueStore.self) private var store
    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button { store.generate() } label: { Label("Shuffle Paper", systemImage: "dice") }
                Button { if let p = store.focusedPage { store.shufflePage(p) } } label: { Label("Shuffle This Page", systemImage: "die.face.3") }
                    .disabled(store.focusedPage.map { $0 == 0 || store.isLocked($0) } ?? true)
                Button { store.addPage() } label: { Label("Add Page", systemImage: "plus.rectangle.portrait") }
                Divider()
                Button { if let p = store.focusedPage { store.setLocked(!store.isLocked(p), page: p) } } label: {
                    Label(store.focusedPage.map(store.isLocked) == true ? "Unlock This Page" : "Lock This Page", systemImage: "lock")
                }
                .disabled(store.focusedPage == nil)
                Button { store.setAllLocked(true) } label: { Label("Lock All Pages", systemImage: "lock") }
                Button { store.setAllLocked(false) } label: { Label("Unlock All Pages", systemImage: "lock.open") }
                    .disabled(!(store.issue.layout?.hasLockedPages ?? false))
                Divider()
                Button(role: .destructive) { store.clearPages() } label: { Label("Clear All Pages", systemImage: "trash") }
            } label: {
                Label("Layout", systemImage: "dice").labelStyle(.titleAndIcon)
            }
            .quietMenu()
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Shuffle, lock, add or clear pages")
            // what's shown, in words: the guides, the inspector, and how close the pages are
            Menu {
                Toggle(isOn: Binding(get: { store.showGuides }, set: { store.showGuides = $0 })) { Label("Guides", systemImage: "rectangle.split.3x1") }
                Toggle(isOn: Binding(get: { store.showInspector }, set: { store.showInspector = $0 })) { Label("Inspector", systemImage: "sidebar.trailing") }
                Toggle(isOn: Binding(get: { store.showSidebar }, set: { v in withAnimation(.snappy) { store.showSidebar = v } })) { Label("Page Thumbnails", systemImage: "sidebar.leading") }
                Divider()
                Button { withAnimation(.snappy(duration: 0.22)) { store.zoom = (store.zoom * 1.25).clamped(0.25, 2) } } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                Button { withAnimation(.snappy(duration: 0.22)) { store.zoom = (store.zoom / 1.25).clamped(0.25, 2) } } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                Button { withAnimation(.snappy(duration: 0.22)) { store.zoomToFit() } } label: { Label("Fit Page Width", systemImage: "arrow.left.and.right") }
                Button { withAnimation(.snappy(duration: 0.22)) { store.zoom = 1 } } label: { Label("Actual Size", systemImage: "1.magnifyingglass") }
            } label: {
                Label("View", systemImage: "eye").labelStyle(.titleAndIcon)
            }
            .quietMenu()
            .menuIndicator(.hidden)
            .fixedSize()
        }
        ToolbarItem(placement: .primaryAction) {
            Button { store.exportPDF() } label: {
                Label("Export PDF", systemImage: "square.and.arrow.up").labelStyle(.titleAndIcon)
            }
            .prominent()
            .help("Save the paper as a print-ready PDF (⇧⌘E)")
        }
    }
}

extension View {
    /// The window's main action for the current step.
    @ViewBuilder func prominent() -> some View {
        buttonStyle(ProminentStyle())
    }
}

/// Step one: the stories, by desk, and the editor.
struct StoriesView: View {
    @Environment(IssueStore.self) private var store

    var body: some View {
        @Bindable var store = store
        SidebarSplit(name: "sidebar", ideal: 280, range: 220...400) {
            SidebarView()
        } detail: {
            if let i = store.selectedIndex {
                // by its id, not its place: somebody else may move the stories about while this one is written
                let a = store.issue.articles[i]
                ArticleEditor(article: Binding(get: { store.issue.articles.first { $0.id == a.id } ?? a },
                                               set: { new in if let i = store.issue.articles.firstIndex(where: { $0.id == a.id }) { store.issue.articles[i] = new } }))
                    .id(a.id)
            } else if let e = store.selectedExtraIndex {
                ExtraEditor(extra: $store.issue.extras[e])
                    .id(store.issue.extras[e].id)
            } else {
                EmptyEditorView()
            }
        }
        .id(store.layoutResets)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // one bar the width of the window: the issue's counts at its ends, the open story's in the middle
            BottomBar { ZStack {
                HStack {
                    Text("\(store.issue.articles.count) stories")
                    Spacer()
                    Text("\(store.totalWords.formatted()) words")
                }
                .padding(.horizontal, 16)
                if let i = store.selectedIndex { StatsBar(article: store.issue.articles[i]) }
            }
            .font(.system(size: 11.5, weight: .medium))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            } }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @Environment(IssueStore.self) private var store

    var body: some View {
        @Bindable var store = store
        // where each story runs, from the layout alone: typing in the editor sets no pages
        let status: [Article.ID: [Int]] = store.issue.paperNotGenerated ? [:] : store.storyPages()
        let order = Desk.allCases.flatMap { store.articles(on: $0).map(\.id) } + store.issue.extras.map(\.id)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Desk.allCases) { desk in
                        let items = store.articles(on: desk)
                        if !items.isEmpty {
                            sectionTitle(desk.rawValue, desk.symbol)
                            ForEach(items) { a in
                                SelectableRow(selected: store.selection == a.id, action: { store.selection = a.id }) {
                                    ArticleRow(article: a, pages: store.issue.paperNotGenerated ? nil : (status[a.id] ?? []))
                                }
                                .id(a.id)
                                .transition(.opacity.combined(with: .move(edge: .leading)))
                                .contextMenu {
                                    if status[a.id]?.isEmpty == false {
                                        Button("Show on Page") { store.showOnPage(a.id) }
                                        Divider()
                                    }
                                    Menu("Move to") {
                                        ForEach(Desk.allCases) { d in
                                            Button(d.rawValue) { move(a.id, to: d) }
                                        }
                                    }
                                    Divider()
                                    Button("Delete", role: .destructive) { store.delete(a.id) }
                                }
                            }
                        }
                    }
                    if !store.issue.extras.isEmpty {
                        sectionTitle("Ads & Graphics", "rectangle.on.rectangle.angled")
                        ForEach(store.issue.extras) { e in
                            SelectableRow(selected: store.selection == e.id, action: { store.selection = e.id }) { ExtraRow(extra: e) }
                                .id(e.id)
                                .contextMenu {
                                    Button("Delete", role: .destructive) { store.removeExtra(e.id) }
                                }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
            .onChange(of: store.selection) { _, id in
                if let id { withAnimation(.snappy) { proxy.scrollTo(id) } }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .onMoveCommand { dir in
            // the arrow keys walk the stories, as they do a list
            guard dir == .up || dir == .down, !order.isEmpty else { return }
            let i = store.selection.flatMap { order.firstIndex(of: $0) } ?? (dir == .down ? -1 : order.count)
            store.selection = order[(i + (dir == .down ? 1 : -1)).clamped(0, order.count - 1)]
        }
        .animation(.snappy, value: store.issue.articles.map(\.id))
        .onDeleteCommand { if let id = store.selection { store.delete(id) } }
        .dropDestination(for: URL.self) { urls, _ in
            // image or PDF files dropped on the sidebar come in as images
            let files = urls.filter { ["png", "jpg", "jpeg", "tif", "tiff", "heic", "gif", "pdf"].contains($0.pathExtension.lowercased()) }
            for u in files { store.addExtra(u.pathExtension.lowercased() == "pdf" ? .ad : .image, file: u) }
            return !files.isEmpty
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                IssueMasthead()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search stories", text: $store.search).textFieldStyle(.plain)
                    if !store.search.isEmpty {
                        Button { store.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel("Clear Search")
                    }
                }
                .font(.callout)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.28), lineWidth: 1))
                .padding(.horizontal, 12).padding(.bottom, 10)
                Hairline()
            }
            .background(Theme.ground)
        }
    }

    private func sectionTitle(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    private func move(_ id: Article.ID, to desk: Desk) {
        guard let i = store.issue.articles.firstIndex(where: { $0.id == id }) else { return }
        store.issue.articles[i].desk = desk
        store.scheduleSave()
    }
}

struct IssueMasthead: View {
    @Environment(IssueStore.self) private var store
    @State private var editing = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { editing = true } label: {
            VStack(alignment: .leading, spacing: 3) {
                Wordmark(size: 28)
                    .contentShape(Rectangle())
                    .highPriorityGesture(TapGesture().onEnded { openWindow(id: "setup") })
                    .help("Typeset Settings")
                Text(dateLine)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.8))
                Text("Vol. \(store.issue.volume) · Ed. \(store.issue.edition)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .background(Masthead())
        .popover(isPresented: $editing, arrowEdge: .bottom) { IssueDetailsForm().padding(16).frame(width: 300) }
        .help("Issue details")
    }

    private var dateLine: String {
        let f = DateFormatter(); f.dateFormat = "EEEE, MMMM d"
        return f.string(from: store.issue.date)
    }
}

struct IssueDetailsForm: View {
    @Environment(IssueStore.self) private var store
    var body: some View {
        @Bindable var store = store
        Form {
            TextField("Volume", text: $store.issue.volume)
            TextField("Edition", text: $store.issue.edition)
            DatePicker("Date", selection: $store.issue.date, displayedComponents: .date)
        }
        .onChange(of: store.issue.date) { store.scheduleSave() }
        .onChange(of: store.issue.volume) { store.scheduleSave() }
        .onChange(of: store.issue.edition) { store.scheduleSave() }
    }
}

struct ArticleRow: View {
    let article: Article
    var pages: [Int]? = nil          // where it runs, once the paper exists

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(article.plainHeadline.isEmpty ? "Untitled story" : article.plainHeadline)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(article.plainHeadline.isEmpty ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)       // the whole headline, however many lines
                Spacer(minLength: 0)
                if let pages, article.body.contains(where: { !$0.trimmed.isEmpty }) {
                    Text(pages.isEmpty ? "on hold" : pages.count == 1 ? "p. \(pages[0])" : "p. \(pages.first!)–\(pages.last!)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .foregroundStyle(pages.isEmpty ? Color.orange : Color.secondary)
                        .background(Capsule().fill(pages.isEmpty ? Color.orange.opacity(0.14) : Color.secondary.opacity(0.12)))
                        .fixedSize()
                }
            }
            HStack(spacing: 5) {
                Text(article.author.isEmpty ? "No byline" : Markup.plain(article.author))
                Text("·")
                Text("\(article.wordCount) words")
                if !article.photos.isEmpty {
                    Image(systemName: article.photos.count > 1 ? "photo.stack" : "photo").imageScale(.small)
                    if article.photos.count > 1 { Text("\(article.photos.count)") }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.vertical, 4)
    }
}

struct EmptyEditorView: View {
    @Environment(IssueStore.self) private var store
    var body: some View {
        ContentUnavailableView {
            Label(store.issue.articles.isEmpty ? "No Stories Yet" : "No Story Selected", systemImage: "newspaper")
        } actions: {
            Button("Paste Article") { store.pasteArticle() }
                .buttonStyle(ProminentStyle())
            HStack {
                Button("New Article") { store.newArticle() }.quiet()
                if PolyWeb.enabled {
                    Button("Add from a Poly Link…") { store.addFromLinkPrompt() }.quiet()
                        .disabled(store.webWork != nil)
                }
            }
        }
    }
}
