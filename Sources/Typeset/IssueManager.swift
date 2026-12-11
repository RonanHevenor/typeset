import SwiftUI
import AppKit
import Observation

/// One `.typeset` file found on this Mac, and what the issue manager shows of it.
struct FoundIssue: Identifiable, Hashable {
    var path: String
    var modified: Date
    var size: Int
    var volume: String
    var edition: String
    var date: Date
    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.deletingPathExtension().lastPathComponent }
    /// Files with the same volume and edition are versions of one issue.
    var issueKey: String { volume.trimmed.uppercased() + "|" + edition.trimmed.uppercased() }
}

/// Every issue file in Downloads and Documents (and the one that's open, wherever it is), for the Setup step's
/// sidebar. Versions of one issue (the same volume and edition) are kept together, the latest saved first; the
/// issues run newest first by their date.
@Observable
final class IssueShelf {
    static let shared = IssueShelf()

    private(set) var issues: [[FoundIssue]] = []
    private(set) var scanning = false
    @ObservationIgnored private var known: [String: FoundIssue] = [:]
    @ObservationIgnored private var again: URL??
    @ObservationIgnored private var scanned = false
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []

    /// Every issue file this Mac knows of, for Cloud Sync. The folders are searched once; after that it's the
    /// list as the app keeps it (it looks again when a file is saved and when the app comes forward).
    @MainActor
    func everyPath() async -> [String] {
        if !scanned {
            if !scanning { refresh(also: nil) }
            await withCheckedContinuation { waiting.append($0) }
        }
        return issues.flatMap { $0.map(\.path) }
    }

    /// Where to look. `TYPESET_ISSUE_DIRS` (paths joined by colons) points a test run somewhere else.
    static var folders: [URL] {
        if let test = ProcessInfo.processInfo.environment["TYPESET_ISSUE_DIRS"] {
            return test.split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
        }
        let fm = FileManager.default
        return fm.urls(for: .downloadsDirectory, in: .userDomainMask) + fm.urls(for: .documentDirectory, in: .userDomainMask)
    }

    /// Looks again, in the background. A file that hasn't changed since it was last read isn't read again.
    func refresh(also extra: URL? = nil) {
        if scanning { again = .some(extra); return }
        scanning = true
        let known = known, folders = Self.folders
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            var found: [FoundIssue] = [], seen: Set<String> = []
            func consider(_ url: URL) {
                let path = url.standardizedFileURL.path
                guard seen.insert(path).inserted,
                      let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let modified = v.contentModificationDate else { return }
                let size = v.fileSize ?? 0
                if let k = known[path], k.modified == modified, k.size == size { found.append(k); return }
                guard let head = Self.peek(url) else { return }
                found.append(FoundIssue(path: path, modified: modified, size: size, volume: head.volume, edition: head.edition, date: head.date))
            }
            for folder in folders {
                guard let walk = fm.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let url as URL in walk {
                    if walk.level > 6 || url.lastPathComponent == "node_modules" { walk.skipDescendants(); continue }
                    if url.pathExtension.lowercased() == IssueFile.fileExtension { consider(url) }
                }
            }
            if let extra, fm.fileExists(atPath: extra.path) { consider(extra) }
            // and everywhere else an issue has been saved or opened from
            for path in KnownFiles.all where fm.fileExists(atPath: path) { consider(URL(fileURLWithPath: path)) }
            DispatchQueue.main.async { self.take(found) }
        }
    }

    private func take(_ found: [FoundIssue]) {
        known = Dictionary(found.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = Dictionary(grouping: found, by: \.issueKey).values
            .map { $0.sorted { $0.modified > $1.modified } }
            .sorted { ($0[0].date, $0[0].modified) > ($1[0].date, $1[0].modified) }
        if sorted != issues { issues = sorted }
        scanning = false
        scanned = true
        waiting.forEach { $0.resume() }
        waiting = []
        if let extra = again { again = nil; refresh(also: extra) }
    }

    private struct Head: Decodable {
        var volume = "", edition = "", date = Date.distantPast
        enum CodingKeys: String, CodingKey { case volume, edition, date }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            volume = (try? c.decodeIfPresent(String.self, forKey: .volume)) ?? ""
            edition = (try? c.decodeIfPresent(String.self, forKey: .edition)) ?? ""
            date = (try? c.decodeIfPresent(Date.self, forKey: .date)) ?? .distantPast
        }
    }

    /// The volume, edition and date in a `.typeset` file, without unpacking its pictures.
    private static func peek(_ url: URL) -> Head? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", url.path, "issue.json"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return try? IssueStore.decoder().decode(Head.self, from: data)
    }
}

/// The Setup step's sidebar: the issues on this Mac. Choosing one makes it the issue the window is working on.
struct IssueManager: View {
    @Environment(IssueStore.self) private var store
    /// Issues whose earlier versions are showing.
    @State private var opened: Set<String> = []
    private var shelf: IssueShelf { .shared }

    var body: some View {
        let current = store.isEditingTemplate ? nil : store.fileURL?.standardizedFileURL.path
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if store.fileURL == nil, !store.isEditingTemplate {
                    SelectableRow(selected: true, action: {}) {
                        IssueLines(title: "Vol. \(store.issue.volume) · Ed. \(store.issue.edition)", date: store.issue.date, detail: "Untitled")
                    }
                }
                ForEach(shelf.issues, id: \.[0].issueKey) { versions in
                    let top = versions[0]
                    let holds = versions.dropFirst().contains { $0.path == current }
                    let showing = versions.count > 1 && (opened.contains(top.issueKey) || holds)
                    SelectableRow(selected: top.path == current, action: { store.switchIssue(to: top.url) }) {
                        IssueLines(title: "Vol. \(top.volume) · Ed. \(top.edition)", date: top.date, detail: top.name,
                                   saved: top.modified, versions: versions.count)
                    }
                    .overlay(alignment: .topTrailing) {
                        if versions.count > 1 {
                            Button {
                                withAnimation(.snappy(duration: 0.18)) { if !opened.insert(top.issueKey).inserted { opened.remove(top.issueKey) } }
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .bold))
                                    .rotationEffect(.degrees(showing ? 90 : 0))
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(top.path == current ? Theme.onInk.opacity(0.7) : Theme.ink.opacity(0.6))
                            .padding(.top, 4).padding(.trailing, 4)
                            .disabled(holds)
                            .accessibilityLabel(showing ? "Hide Earlier Versions" : "Show Earlier Versions")
                        }
                    }
                    .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([top.url]) } }
                    if showing {
                        ForEach(versions.dropFirst()) { v in
                            SelectableRow(selected: v.path == current, action: { store.switchIssue(to: v.url) }) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(v.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                                    Text(IssueLines.stamp(v.modified)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .padding(.vertical, 4)
                            }
                            .padding(.leading, 14)
                            .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([v.url]) } }
                        }
                    }
                }
                CloudVersions()
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                IssueMasthead()
                HStack(spacing: 8) {
                    Text("Issues").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    if shelf.scanning && shelf.issues.isEmpty { ProgressView().controlSize(.mini) }
                    Spacer()
                    Button { store.openCommand() } label: { Image(systemName: "folder") }
                        .accessibilityLabel("Open…").help("Open…")
                    Button { store.newIssueCommand() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New Issue").help("New Issue")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink.opacity(0.75))
                .padding(.horizontal, 18).padding(.bottom, 10)
                Hairline()
            }
            .background(Theme.ground)
        }
        .onAppear { shelf.refresh(also: store.fileURL) }
        .onChange(of: store.fileURL) { _, url in shelf.refresh(also: url) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in shelf.refresh(also: store.fileURL) }
    }
}

/// An issue in the manager: its volume and edition, its date, and the file it's in.
struct IssueLines: View {
    let title: String
    let date: Date
    let detail: String
    var saved: Date? = nil
    var versions = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            if date > .distantPast {
                Text(date.formatted(date: .long, time: .omitted)).font(.caption).lineLimit(1)
            }
            Text(saved.map { "\(detail) · \(Self.stamp($0))" } ?? detail)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if versions > 1 {
                Text("\(versions) versions").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
        .padding(.trailing, 16)
    }

    /// When a file was last saved: the time today, else the day.
    static func stamp(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened) : d.formatted(date: .abbreviated, time: .omitted)
    }
}
