import AppKit

/// Other copies of Typeset on this Mac (same bundle id, another place), which the setup window offers to replace.
enum OldVersions {
    static func find() -> [URL] {
        guard let id = Bundle.main.bundleIdentifier else { return [] }
        let me = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        var seen = Set<String>()
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
            .map { $0.resolvingSymlinksInPath().standardizedFileURL }
            .filter { $0 != me && !$0.path.hasPrefix("/Volumes/") && !$0.path.contains("/.Trash/")
                && FileManager.default.fileExists(atPath: $0.path) && seen.insert($0.path).inserted }
    }

    static func version(of app: URL) -> String {
        (Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String).map { "Version \($0)" } ?? ""
    }

    /// Put the old copies in the Trash. Run from a disk image, this copy then takes the place of the first one in an
    /// Applications folder (else /Applications) and reopens from there. Returns the paths that couldn't be replaced.
    static func replace(_ others: [URL]) -> [String] {
        let fm = FileManager.default
        let me = Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL
        var failed: [String] = []
        var spot: URL?
        for url in others {
            do {
                try fm.trashItem(at: url, resultingItemURL: nil)
                if spot == nil, url.path.contains("/Applications/") { spot = url }
            } catch { failed.append(url.path) }
        }
        guard me.path.hasPrefix("/Volumes/") else { return failed }
        let dest = spot?.deletingLastPathComponent().appendingPathComponent("Typeset Delta.app") ?? URL(fileURLWithPath: "/Applications/Typeset Delta.app")
        do {
            if fm.fileExists(atPath: dest.path) { try fm.trashItem(at: dest, resultingItemURL: nil) }
            try fm.copyItem(at: me, to: dest)
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: dest, configuration: config) { _, _ in
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        } catch { failed.append(dest.path) }
        return failed
    }
}
