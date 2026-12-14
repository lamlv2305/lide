import AppKit

enum GitState: Character {
    case modified = "M", untracked = "U", added = "A", deleted = "D", renamed = "R", conflict = "!"

    /// Zed One Dark / One Light git colors
    var color: NSColor {
        switch self {
        case .modified: Style.dyn { $0.gitMod }
        case .untracked, .renamed, .added: Style.dyn { $0.gitAdd }
        case .deleted: Style.dyn { $0.gitDel }
        case .conflict: Style.dyn { $0.error }
        }
    }

    /// Which state a folder shows when its files differ.
    var rank: Int {
        switch self {
        case .untracked: 1
        case .added, .renamed: 2
        case .modified: 3
        case .deleted: 4
        case .conflict: 5
        }
    }
}

/// git status for every open folder: one GitStatus each. Answers for a file come from the folder that holds it (the deepest).
final class GitWorkspace {
    var onChange: () -> Void = {}
    private(set) var parts: [GitStatus] = []
    var roots: [URL] {
        get { parts.compactMap(\.root) }
        set {
            parts = newValue.map { u in
                let g = GitStatus()
                g.root = u
                g.onChange = { [weak self] in self?.onChange() }
                return g
            }
        }
    }
    var root: URL? { get { roots.first } set { roots = newValue.map { [$0] } ?? [] } }

    func refresh() { parts.forEach { $0.refresh() } }

    private func part(_ url: URL) -> GitStatus? {
        let p = url.resolvingSymlinksInPath().path
        return parts.filter { $0.root.map { pathInside(p, root: $0.resolvingSymlinksInPath().path) } ?? false }
            .max { ($0.root?.path.count ?? 0) < ($1.root?.path.count ?? 0) }
    }
    func state(_ url: URL, isDir: Bool) -> GitState? { part(url)?.state(url, isDir: isDir) }
    func isIgnored(_ url: URL) -> Bool { part(url)?.isIgnored(url) ?? false }

    /// The first folder's branch; branch(for:) gives the one of the folder holding a file.
    var branch: String { parts.first?.branch ?? "" }
    func branch(for url: URL?) -> String { url.flatMap(part)?.branch ?? branch }

    /// Changed files of every folder, once each (two folders can sit in one repo); with several folders the repo's name comes first.
    var changed: [(rel: String, url: URL)] {
        var seen = Set<String>(), out: [(rel: String, url: URL)] = []
        for g in parts {
            for c in g.changed where seen.insert(c.url.path).inserted {
                out.append((parts.count > 1 ? (g.repoName ?? "") + "/" + c.rel : c.rel, c.url))
            }
        }
        return out
    }
}

/// git status for one folder. Runs in the background, after the window is up, and again on save
/// and when lide comes back to the front.
final class GitStatus {
    var root: URL?
    var onChange: () -> Void = {}
    private(set) var branch = "" // current branch (short sha when detached), empty outside a repo
    private var top: String? // repo root, real path
    private var files: [String: GitState] = [:]
    private var dirs: [String: GitState] = [:]
    private var ignored: Set<String> = [] // .gitignore'd paths, folders without the trailing "/"
    private var running = false, again = false

    func refresh() {
        guard let root else { return }
        guard LSPHub.isTrusted(root) else { // restricted: no git at all, not even rev-parse
            branch = ""; top = nil; files = [:]; dirs = [:]; ignored = []
            onChange()
            return
        }
        if running { again = true; return }
        running = true
        DispatchQueue.global(qos: .utility).async {
            let result = GitStatus.load(root)
            let branch = GitStatus.branch(root)
            DispatchQueue.main.async {
                self.running = false
                if self.root == root {
                    self.branch = branch
                    self.top = result?.top
                    self.files = result?.files ?? [:]
                    self.ignored = result?.ignored ?? []
                    self.dirs = GitStatus.folders(self.files)
                    self.onChange()
                }
                if self.again { self.again = false; self.refresh() }
            }
        }
    }

    var repoName: String? { top.map { ($0 as NSString).lastPathComponent } }

    /// Changed files (paths in the repo), for the activity bar's list.
    var changed: [(rel: String, url: URL)] {
        guard let top else { return [] }
        return files.keys.sorted().map { ($0, URL(fileURLWithPath: top).appendingPathComponent($0)) }
    }

    func state(_ url: URL, isDir: Bool) -> GitState? {
        guard let top else { return nil }
        let p = url.resolvingSymlinksInPath().path
        guard p.hasPrefix(top + "/") else { return nil }
        let rel = String(p.dropFirst(top.count + 1))
        return isDir ? dirs[rel] : files[rel]
    }

    /// Shown dimmed in the tree, like VS Code. Inside an ignored folder counts too.
    func isIgnored(_ url: URL) -> Bool {
        guard let top, !ignored.isEmpty else { return false }
        let p = url.resolvingSymlinksInPath().path
        guard p.hasPrefix(top + "/") else { return false }
        var rel = Substring(p.dropFirst(top.count + 1))
        while true {
            if ignored.contains(String(rel)) { return true }
            guard let slash = rel.lastIndex(of: "/") else { return false }
            rel = rel[..<slash]
        }
    }

    /// The file as staged in git (what VS Code diffs against), or nil if untracked or not in a repo.
    static func stagedText(_ url: URL) -> String? {
        let dir = url.deletingLastPathComponent()
        guard LSPHub.isTrusted(url), !definesFilter(in: dir) else { return nil }
        return git(["show", ":./" + url.lastPathComponent], in: dir).flatMap { String(data: $0, encoding: .utf8) }
    }

    // MARK: running git

    /// A repo's own config can name a filter (filter.x.clean) that git runs on status/show. Then we don't ask git for file states.
    /// --includes: an include.path in the repo config counts too. Global config is the user's own and is not checked.
    /// Scopes local and worktree (.git/config, .git/config.worktree) count; global and system do not (git-lfs keeps working).
    static func definesFilter(in dir: URL) -> Bool {
        guard let r = run(["config", "--show-scope", "--includes", "--get-regexp", #"^filter\."#], in: dir) else { return true }
        return filterVerdict(status: r.status, out: r.out)
    }

    /// git config exits 0 with matches, 1 with none. Anything else (old git without --show-scope, broken repo) fails closed.
    static func filterVerdict(status: Int32, out: Data) -> Bool {
        status == 0 ? filterIsLocal(out) : status != 1
    }

    static func filterIsLocal(_ out: Data) -> Bool {
        String(decoding: out, as: UTF8.self).split(separator: "\n").contains {
            let scope = $0.prefix { $0 != "\t" && $0 != " " }
            return scope == "local" || scope == "worktree"
        }
    }

    private static func git(_ args: [String], in dir: URL) -> Data? {
        run(args, in: dir).flatMap { $0.status == 0 ? $0.out : nil }
    }

    private static func run(_ args: [String], in dir: URL) -> (status: Int32, out: Data)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git") // ponytail: Xcode's git; read PATH if that ever matters
        // A repo's own .git/config can make status run a program (core.fsmonitor). Never allow it.
        p.arguments = ["-c", "core.fsmonitor=false", "-C", dir.path] + args
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0" // don't take index.lock while the user may be running git
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, data)
    }

    private static func branch(_ root: URL) -> String {
        guard LSPHub.isTrusted(root) else { return "" }
        let b = git(["rev-parse", "--abbrev-ref", "HEAD"], in: root).flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if b != "HEAD" { return b }
        return git(["rev-parse", "--short", "HEAD"], in: root).flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func load(_ root: URL) -> (top: String, files: [String: GitState], ignored: Set<String>)? {
        guard LSPHub.isTrusted(root), !definesFilter(in: root), let t = git(["rev-parse", "--show-toplevel"], in: root),
              let top = String(data: t, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let status = git(["status", "--porcelain=v1", "-z", "--untracked-files=all", "--ignored=matching", "--ignore-submodules=all"], in: root)
        else { return nil } // not a repo, or no git
        let p = parse(status)
        return (URL(fileURLWithPath: top).resolvingSymlinksInPath().path, p.files, p.ignored)
    }

    /// Parse "git status --porcelain=v1 -z": "XY path\0", renames add "\0oldpath".
    static func parse(_ data: Data) -> (files: [String: GitState], ignored: Set<String>) {
        var out: [String: GitState] = [:]
        var ignored: Set<String> = []
        let parts = data.split(separator: 0, omittingEmptySubsequences: false)
        var i = 0
        while i < parts.count {
            let e = parts[i]
            i += 1
            guard e.count > 3 else { continue }
            let x = Character(UnicodeScalar(e[e.startIndex])), y = Character(UnicodeScalar(e[e.startIndex + 1]))
            if x == "R" || x == "C" { i += 1 } // skip the old path
            let path = String(decoding: e.dropFirst(3), as: UTF8.self)
            if x == "!" { ignored.insert(path.hasSuffix("/") ? String(path.dropLast()) : path); continue }
            out[path] = state(x, y)
        }
        return (out, ignored)
    }

    private static func state(_ x: Character, _ y: Character) -> GitState {
        if x == "?" { return .untracked }
        if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") { return .conflict }
        if x == "A" { return .added }
        if x == "R" || x == "C" { return .renamed }
        if x == "D" || y == "D" { return .deleted }
        return .modified
    }

    /// Each folder takes the strongest state of anything inside it.
    static func folders(_ files: [String: GitState]) -> [String: GitState] {
        var dirs: [String: GitState] = [:]
        for (path, st) in files {
            var parts = path.split(separator: "/").dropLast()
            while !parts.isEmpty {
                let d = parts.joined(separator: "/")
                if (dirs[d]?.rank ?? 0) < st.rank { dirs[d] = st }
                parts = parts.dropLast()
            }
        }
        return dirs
    }
}

/// Two open folders in two repos: each file gets its own repo's state, each folder its own branch.
func gitWorkspaceSelfTest() {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("lide-gitws-\(getpid())").resolvingSymlinksInPath()
    let a = tmp.appendingPathComponent("a"), b = tmp.appendingPathComponent("b")
    defer { try? fm.removeItem(at: tmp) }
    for (d, br) in [(a, "main-a"), (b, "main-b")] {
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        try? "one\n".write(to: d.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "git init -q -b \(br) && git -c user.name=t -c user.email=t@t add f.txt && git -c user.name=t -c user.email=t@t commit -qm x"]
        p.currentDirectoryURL = d
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { print("git workspace: SKIPPED (no git)"); return }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { print("git workspace: SKIPPED (git init failed)"); return }
        LSPHub.trustForThisRun(d) // git runs only in trusted folders; not saved
    }
    try? "two\n".write(to: b.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
    let g = GitWorkspace()
    g.roots = [a, b]
    var changes = 0
    g.onChange = { changes += 1 }
    g.refresh()
    let end = Date(timeIntervalSinceNow: 10)
    while changes < 2 && Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
    precondition(g.state(b.appendingPathComponent("f.txt"), isDir: false) == .modified && g.state(a.appendingPathComponent("f.txt"), isDir: false) == nil,
                 "each file gets its own repo's state")
    precondition(g.branch(for: a.appendingPathComponent("f.txt")) == "main-a" && g.branch(for: b.appendingPathComponent("f.txt")) == "main-b", "each folder its branch")
    precondition(g.changed.map(\.rel) == ["b/f.txt"], "changed files across folders, repo name first: \(g.changed.map(\.rel))")
}
