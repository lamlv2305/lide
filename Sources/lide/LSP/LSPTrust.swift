import Foundation

// MARK: trust (restricted mode)

/// A trusted folder, remembered by real path plus device and inode: a folder swapped in under the same name is not trusted.
struct LSPTrustRecord: Equatable { var path: String; var dev: UInt64; var ino: UInt64 }

/// True when path is root or inside it, comparing whole path components ("/a/foobar" is not inside "/a/foo").
func pathInside(_ path: String, root: String) -> Bool {
    let a = URL(fileURLWithPath: path).pathComponents, b = URL(fileURLWithPath: root).pathComponents
    return a.count >= b.count && Array(a.prefix(b.count)) == b
}

final class LSPTrustStore {
    static let shared = LSPTrustStore(defaults: .standard)
    var home = NSHomeDirectory() // tests change it
    private let defaults: UserDefaults
    private let key = "lide.trustedRoots"
    private var session: [LSPTrustRecord] = [] // trustForThisRun: never written to disk

    init(defaults: UserDefaults) { self.defaults = defaults }

    /// Entries that are too broad are dropped, whoever saved them (an earlier build may have kept /Volumes/T9).
    var saved: [LSPTrustRecord] {
        let h = LSPTrustStore.resolved(URL(fileURLWithPath: home))
        return (defaults.array(forKey: key) as? [[String: Any]] ?? []).compactMap {
            guard let p = $0["path"] as? String, let d = $0["dev"] as? UInt64, let i = $0["ino"] as? UInt64,
                  !LSPTrustStore.tooBroad(p, home: h) else { return nil }
            return LSPTrustRecord(path: p, dev: d, ino: i)
        }
    }

    private static func resolved(_ url: URL) -> String { url.resolvingSymlinksInPath().path }

    private static func identity(_ path: String) -> LSPTrustRecord? {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return LSPTrustRecord(path: path, dev: UInt64(truncatingIfNeeded: st.st_dev), ino: UInt64(st.st_ino))
    }

    /// File or folder: trusted when inside a trusted root that is still the same folder on disk.
    func isTrusted(_ url: URL) -> Bool {
        let p = LSPTrustStore.resolved(url)
        return (saved + session).contains { pathInside(p, root: $0.path) && LSPTrustStore.identity($0.path) == $0 }
    }

    /// Too much to trust in one click: "/" and every parent of home, home itself, any folder at depth 2 or less (a whole disk under /Volumes),
    /// and ~/Downloads, ~/Desktop, ~/Documents themselves (folders inside them are fine).
    static func tooBroad(_ p: String, home: String) -> Bool {
        let c = URL(fileURLWithPath: p).pathComponents
        if pathInside(home, root: p) { return true }
        if c.count <= 3 { return true } // depth 2 or less: /tmp, /opt, /Applications, /Volumes, /Volumes/<disk>, /Users/<name>
        return ["Downloads", "Desktop", "Documents"].contains { p == home + "/" + $0 }
    }

    /// Refuses "/", the home folder itself and anything that is not a folder.
    @discardableResult
    func trust(_ root: URL, persist: Bool = true) -> Bool {
        let p = LSPTrustStore.resolved(root)
        guard !LSPTrustStore.tooBroad(p, home: LSPTrustStore.resolved(URL(fileURLWithPath: home))), let rec = LSPTrustStore.identity(p) else { return false }
        if persist {
            let kept = saved.filter { $0.path != rec.path }
            defaults.set((kept + [rec]).map { ["path": $0.path, "dev": $0.dev, "ino": $0.ino] as [String: Any] }, forKey: key)
        } else {
            session.removeAll { $0.path == rec.path }
            session.append(rec)
        }
        return true
    }
}
