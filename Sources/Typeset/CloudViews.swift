import SwiftUI
import AppKit

// What Cloud Sync shows: the coloured box at the right end of every bottom bar, its part of the settings window,
// and other people's versions in the issue manager.

extension CloudSync {
    static func size(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = bytes >= 1_000_000_000 ? [.useGB] : [.useMB]
        return f.string(fromByteCount: bytes)
    }
}

/// What has become of the work, at the right end of the bottom bar: Unsaved while there are changes not yet
/// written, Saving while they're written and sent, Sync complete once the server has them, and Saved locally when
/// they're on this Mac but couldn't be sent. Clicking it shows who's signed in and the server's space.
struct SyncBadge: View {
    @State private var cloud = CloudSync.shared
    @State private var showing = false
    @State private var pulse = false
    @Environment(\.openWindow) private var openWindow

    private enum Phase: Equatable { case unsaved, saving, complete, waiting(String), local(String) }

    private var phase: Phase {
        // an issue that's open with everybody's changes going in as they're made
        switch LiveIssue.shared.phase {
        case .complete?: return .complete
        case .saving?: return .saving
        case .local?: return .local("")
        case nil: break
        }
        if cloud.localSave == .unsaved { return .unsaved }
        if cloud.localSave == .saving { return .saving }
        switch cloud.state {
        case .off, .complete: return .complete
        case .syncing: return .saving
        case .waiting(let why): return .waiting(why)
        case .problem(let why): return .local(why)
        }
    }

    private var look: (color: Color, text: String) {
        switch phase {
        case .unsaved: (Color(red: 0.80, green: 0.50, blue: 0.10), "Unsaved")
        case .saving: (Color(red: 0.14, green: 0.45, blue: 0.94), "Saving")
        case .complete: (Color(red: 0.16, green: 0.62, blue: 0.29), "Sync complete")
        case .waiting(let why): (Color(red: 0.14, green: 0.45, blue: 0.94), why)
        case .local: (Color(white: 0.34), "Saved locally")
        }
    }

    @ViewBuilder private var mark: some View {
        switch phase {
        case .unsaved:
            boxed(Circle().fill(.white).frame(width: 5, height: 5))
        case .complete:
            boxed(Image(systemName: "checkmark").font(.system(size: 8.5, weight: .heavy)))
        case .saving:
            boxed(Image(systemName: "cloud.fill").font(.system(size: 8, weight: .bold)).opacity(pulse ? 0.25 : 1))
                .onAppear { pulse = false; withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true } }
        case .waiting:
            boxed(Image(systemName: "cloud.fill").font(.system(size: 8, weight: .bold)))
        case .local:
            Image(systemName: "wifi.slash").font(.system(size: 12, weight: .semibold))
        }
    }

    private func boxed(_ image: some View) -> some View {
        image.frame(width: 15, height: 15)
            .overlay(RoundedRectangle(cornerRadius: 3.5, style: .continuous).strokeBorder(.white, lineWidth: 1.3))
    }

    var body: some View {
        if cloud.state != .off {
            Button { showing.toggle() } label: {
                // as wide as its widest label, so the box doesn't change size as the state does
                ZStack {
                    ForEach(["Unsaved", "Saving", "Sync complete", "Saved locally"], id: \.self) { t in
                        HStack(spacing: 7) {
                            Color.clear.frame(width: 15, height: 15)
                            Text(t).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).fixedSize()
                        }
                        .hidden()
                    }
                    // one label fades and slides out as the next comes in
                    HStack(spacing: 7) {
                        mark
                        Text(look.text).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).fixedSize()
                    }
                    .id(look.text)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 4)), removal: .opacity.combined(with: .offset(y: -4))))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .frame(maxHeight: .infinity)
                .background(look.color)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .animation(.easeInOut(duration: 0.32), value: phase)
            .accessibilityLabel("Cloud Sync: \(look.text)")
            .popover(isPresented: $showing, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Cloud Sync").font(.headline)
                    if let u = cloud.user { Text(u.name.isEmpty ? u.email : u.name) }
                    if case .problem(let why) = cloud.state { Text(why).foregroundStyle(.secondary) }
                    CloudSpace()
                    Button("Typeset Settings…") { showing = false; openWindow(id: "setup") }
                        .buttonStyle(QuietStyle())
                }
                .padding(16)
                .frame(minWidth: 230, alignment: .leading)
            }
        }
    }
}

/// The server's space: a bar, what the issues take up, and what's left.
struct CloudSpace: View {
    @State private var cloud = CloudSync.shared
    var body: some View {
        if let d = cloud.disk, d.total > 0 {
            VStack(alignment: .leading, spacing: 5) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.ink.opacity(0.14))
                        Capsule().fill(Theme.ink).frame(width: max(3, g.size.width * (1 - CGFloat(d.free) / CGFloat(d.total))))
                    }
                }
                .frame(width: 200, height: 4)
                Text("\(CloudSync.size(d.used)) used · \(CloudSync.size(d.free)) free")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

/// A bottom bar with the sync box at its right end, as tall as the bar.
struct BottomBar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 0) {
            content.frame(maxWidth: .infinity)
            SyncBadge()
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.raised)
        .overlay(alignment: .top) { Hairline() }
    }
}

/// Cloud Sync in the settings window: the server, and signing in with a CMS account.
struct CloudSettings: View {
    @State private var setup = Setup.shared
    @State private var cloud = CloudSync.shared
    @State private var email = ""
    @State private var password = ""
    let number: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(number). Cloud Sync").font(.title2.weight(.semibold))
                Text("Optional").font(.callout).foregroundStyle(.secondary)
            }
            SwiftUI.Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Server").gridColumnAlignment(.trailing)
                    TextField("e.g. news.example.edu/typeset", text: $setup.paper.syncServer)
                        .onSubmit { cloud.begin() }
                }
                if CloudSync.server != nil {
                    if let u = cloud.user {
                        GridRow {
                            Text("Account")
                            HStack(spacing: 12) {
                                Text(u.name.isEmpty ? u.email : "\(u.name) · \(u.email)").lineLimit(1)
                                Button("Sign Out") { cloud.signOut() }
                            }
                        }
                        GridRow(alignment: .top) {
                            Text("Space")
                            CloudSpace()
                        }
                    } else {
                        GridRow {
                            Text("Email")
                            TextField("CMS email", text: $email).textContentType(.username)
                        }
                        GridRow {
                            Text("Password")
                            SecureField("CMS password", text: $password).textContentType(.password)
                                .onSubmit { signIn() }
                        }
                        GridRow {
                            Text("")
                            HStack(spacing: 12) {
                                Button(cloud.signingIn ? "Signing In…" : "Sign In") { signIn() }
                                    .disabled(cloud.signingIn || email.trimmed.isEmpty || password.isEmpty)
                                if let why = cloud.signInProblem { Text(why).foregroundStyle(.red).lineLimit(2) }
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: setup.paper.syncServer) { _, _ in cloud.serverChanged() }
        .onChange(of: cloud.user) { _, u in if u != nil { password = "" } }
    }

    private func signIn() {
        guard !email.trimmed.isEmpty, !password.isEmpty else { return }
        cloud.signIn(email: email.trimmed, password: password)
    }
}

/// Other people's versions on the server, under the issues in the issue manager. Choosing one opens it, with whoever
/// is in it already.
struct CloudVersions: View {
    @Environment(IssueStore.self) private var store
    @State private var cloud = CloudSync.shared
    @State private var fetching: String?
    @State private var problem: String?

    private static let day: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    var body: some View {
        if !cloud.others.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "cloud").font(.system(size: 10, weight: .semibold))
                Text("From Others").font(.caption.weight(.semibold))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
            ForEach(cloud.others.sorted { ($0.date, $0.updated) > ($1.date, $1.updated) }) { f in
                SelectableRow(selected: false, action: { open(f) }) {
                    HStack {
                        IssueLines(title: "Vol. \(f.volume) · Ed. \(f.issue)", date: Self.day.date(from: f.date) ?? .distantPast,
                                   detail: "\(f.owner.name) · \(f.title)", saved: f.saved)
                        if fetching == f.id { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(fetching != nil)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red).padding(.horizontal, 10) }
        }
    }

    private func open(_ f: CloudFile) {
        fetching = f.id
        problem = nil
        Task { @MainActor in
            defer { fetching = nil }
            do {
                let url = try await cloud.join(f)
                store.switchIssue(to: url)
            } catch { problem = CloudAPI.failure(error).reason }
        }
    }
}
