import AppKit

/// Finds language servers, starts one per server binary and open folder, routes docs to them.
final class LSPHub {
    static let shared = LSPHub()
    /// The open folders. Each needs its own trust; a server starts in the folder that holds the file.
    var roots: [URL] = [] { didSet { searchDirs = nil } }
    /// The first open folder (where files outside every folder go).
    var root: URL? { get { roots.first } set { roots = newValue.map { [$0] } ?? [] } }

    /// The open folder that holds url (the deepest, when folders nest); nil when it is in none.
    func folder(for url: URL) -> URL? {
        let p = url.resolvingSymlinksInPath().path
        return roots.filter { pathInside(p, root: $0.resolvingSymlinksInPath().path) }.max { $0.path.count < $1.path.count }
    }
    private static func key(_ cmd: String, _ root: URL) -> String { cmd + "\u{0}" + root.path }
    private static func cmd(ofKey k: String) -> String { String(k.split(separator: "\u{0}", maxSplits: 1).first ?? "") }
    /// Every folder's server for cmd, in folder order.
    func clients(of cmd: String) -> [LSPClient] {
        let inOrder = roots.compactMap { clients[Self.key(cmd, $0)] }
        return inOrder + clients.filter { e in Self.cmd(ofKey: e.key) == cmd && !inOrder.contains { $0 === e.value } }.map(\.value)
    }
    /// The server for cmd in the folder that holds url (the first folder for a file in none).
    func client(_ cmd: String, for url: URL) -> LSPClient? { (folder(for: url) ?? root).flatMap { clients[Self.key(cmd, $0)] } }
    var onTokens: (Doc) -> Void = { _ in }
    var onDiagnostics: (URL, [LSPDiagnostic]) -> Void = { _, _ in }
    var onStatus: (String, LSPStatus) -> Void = { _, _ in } // server command, new status
    var onApplyEdit: (LSPWorkspaceEdit) -> Bool = { _ in false } // a server asks us to change files (after a command we ran)

    /// A running server for project-wide requests (workspace symbols): the current doc's, else any ready one.
    func anyReady(prefer: LSPClient?) -> LSPClient? {
        if let p = prefer, p.status == .ready { return p }
        return clients.values.first { $0.status == .ready }
    }
    private(set) var statuses: [String: LSPStatus] = [:] // ponytail: per command, not per folder; status(for:) reads the doc's own server first
    private(set) var diagnostics: [URL: [LSPDiagnostic]] = [:]
    private var clients: [String: LSPClient] = [:]
    private var path: [String]? { didSet { searchDirs = nil } } // as found, before sanitizePath
    private var searchDirs: (root: String?, dirs: [String])? // path after sanitizePath, for this root (find runs often: Lang.server)
    private var waiting: [() -> Void] = []
    private struct Restricted { weak var doc: Doc?; var server: (cmd: String, args: [String])?; var langId: String? }
    private var restricted: [Restricted] = []
    var onTrustChange: () -> Void = {} // after trust changed and restricted docs were re-attached
    static let trustDidChange = Notification.Name("lide.lspTrustDidChange")

    // MARK: trust. A folder you did not trust never gets a language server (servers run project code: build scripts, node_modules).

    static func isTrusted(_ url: URL) -> Bool { LSPTrustStore.shared.isTrusted(url) }

    /// Remember this folder across runs. False for "/", the home folder and anything that is not a folder.
    @discardableResult
    static func trust(_ root: URL) -> Bool {
        guard LSPTrustStore.shared.trust(root) else { return false }
        shared.trustChanged()
        return true
    }

    /// For headless flags the user started themselves: trusted until the process ends, not saved.
    static func trustForThisRun(_ root: URL) {
        if LSPTrustStore.shared.trust(root, persist: false) { shared.trustChanged() }
    }

    private func trustChanged() {
        let r = restricted
        restricted = []
        for e in r { if let d = e.doc { attach(d, server: e.server, langId: e.langId) } } // still untrusted ones land back in the list
        onTrustChange()
        NotificationCenter.default.post(name: LSPHub.trustDidChange, object: self)
    }

    /// .restricted when the doc has a server but its folder (or the workspace) is not trusted; else the server's status.
    /// (A separate type: adding a case to LSPStatus would break the exhaustive switch in EditorUI.statusInfo.)
    func status(for d: Doc) -> LSPDocStatus? {
        guard let cmd = clients.first(where: { d.lsp != nil && $0.value === d.lsp }).map({ Self.cmd(ofKey: $0.key) }) ?? d.server?.cmd else { return nil } // running one first: the pick can change
        guard allowed(d.url) else { return .restricted }
        if let c = d.lsp, clients.values.contains(where: { $0 === c }) { return .server(c.status) } // this folder's own server
        return statuses[cmd].map { .server($0) }
    }

    /// The file and its folder must both be trusted: the server starts in that folder. Trusting one open folder trusts no other.
    func allowed(_ url: URL) -> Bool {
        guard let r = folder(for: url) ?? root else { return false }
        return LSPHub.isTrusted(url) && LSPHub.isTrusted(r)
    }

    /// An app started from Finder has no shell PATH, so ask the login shell once, off the main thread.
    func resolvePath(then done: @escaping () -> Void = {}) {
        DispatchQueue.global().async {
            let p = shellPath()
            DispatchQueue.main.async {
                self.path = p
                Ripgrep.dirs = sanitizePath(p, roots: self.roots)
                self.statuses = self.statuses.filter { $0.value != .notFound } // look again on the new PATH
                let w = self.waiting
                self.waiting = []
                w.forEach { $0() }
                done()
            }
        }
    }

    /// Full path of a server binary on the sanitized PATH; nil if missing or PATH isn't known yet.
    func find(_ cmd: String) -> String? {
        if let p = ServerPaths.get(cmd), ServerPaths.problem(p, roots: roots) == nil { // picked by hand in Settings
            return p // ponytail: the real path was checked but the picked one runs (rustup/swiftly proxies dispatch on argv[0]); a link swap needs write access outside the project
        }
        if cmd.contains("/") { // a full path from servers.json
            let p = (cmd as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: p) ? p : nil
        }
        guard let path else { return nil }
        if searchDirs == nil { searchDirs = (nil, sanitizePath(path, roots: roots)) } // cleared when PATH or the folders change
        return searchDirs!.dirs.lazy.map { $0 + "/" + cmd }.first(where: FileManager.default.isExecutableFile)
    }

    /// Binary of the running server for cmd, nil when none was started.
    /// With url: that file's folder's server; without: the first folder's.
    func exe(for cmd: String, at url: URL? = nil) -> String? { pick(cmd, url)?.exe }
    func client(_ cmd: String) -> LSPClient? { clients(of: cmd).first }
    func version(for cmd: String, at url: URL? = nil) -> String? { pick(cmd, url)?.version }
    func failure(for cmd: String, at url: URL? = nil) -> String? { pick(cmd, url)?.failure }
    private func pick(_ cmd: String, _ url: URL?) -> LSPClient? { url.map { client(cmd, for: $0) } ?? clients(of: cmd).first }

    /// typescript-language-server needs a TypeScript. A project without one (here or in a parent folder)
    /// gets the global install that sits next to the server's own, like VS Code falls back to its bundled one.
    static func tsserverFallback(exe: String, root: URL) -> String? {
        let fm = FileManager.default
        var dir = root.standardizedFileURL.path as NSString // string walk: on macOS 15 Foundation the URL parent of "/" is "/..", forever
        while true {
            if fm.fileExists(atPath: dir.appendingPathComponent("node_modules/typescript/lib/tsserver.js")) { return nil }
            let up = dir.deletingLastPathComponent as NSString
            if up.length == 0 || up == dir { break }
            dir = up
        }
        var d = URL(fileURLWithPath: exe).resolvingSymlinksInPath()
        while d.path != "/" {
            d.deleteLastPathComponent()
            if d.lastPathComponent == "node_modules" {
                let t = d.appendingPathComponent("typescript/lib/tsserver.js")
                return fm.fileExists(atPath: t.path) ? t.path : nil
            }
        }
        return nil
    }

    /// Stop the servers for cmd (every folder) and forget them; the caller attaches its docs again. Their diagnostics are dropped.
    func restart(_ cmd: String, files: [URL]) {
        for k in clients.keys where Self.cmd(ofKey: k) == cmd { clients.removeValue(forKey: k)?.stop() }
        statuses[cmd] = nil
        for u in files { diagnostics[u] = nil }
    }

    func reset(root: URL) { reset(roots: [root]) }

    /// New set of open folders: every server stops (a running one's PATH may hold a folder just added); the caller attaches docs again.
    func reset(roots: [URL]) {
        shutdown()
        waiting = [] // attaches queued for the old folders: the caller attaches again
        self.roots = roots
        if let path { Ripgrep.dirs = sanitizePath(path, roots: roots) }
    }

    private func setStatus(_ cmd: String, _ s: LSPStatus) {
        statuses[cmd] = s
        onStatus(cmd, s)
    }

    /// server/langId override what the Doc's Lang says (for files Lang does not know yet).
    func attach(_ d: Doc, server: (cmd: String, args: [String])? = nil, langId: String? = nil) {
        guard server ?? d.server != nil, !roots.isEmpty else { return }
        guard allowed(d.url) else {
            d.lsp = nil
            restricted.removeAll { $0.doc == nil || $0.doc === d }
            restricted.append(Restricted(doc: d, server: server, langId: langId))
            return
        }
        guard let path else { waiting.append { [weak self, weak d] in if let d { self?.attach(d, server: server, langId: langId) } }; return }
        guard let server = server ?? d.server, let root = folder(for: d.url) ?? root else { return } // after PATH is known: d.server picks the first installed candidate
        let clean = sanitizePath(path, roots: roots)
        let key = Self.key(server.cmd, root)
        var client = clients[key]
        if client == nil {
            guard statuses[server.cmd] != .notFound else { return }
            guard let exe = find(server.cmd) else {
                FileHandle.standardError.write("lide: \(server.cmd) not found on PATH, using basic colors\n".data(using: .utf8)!)
                setStatus(server.cmd, .notFound)
                return
            }
            var opts = ServerSettings.for(server.cmd)
            if server.cmd == "typescript-language-server", let ts = LSPHub.tsserverFallback(exe: exe, root: root) { opts["tsserver"] = ["path": ts] }
            let c = LSPClient(exe: exe, args: server.args, root: root, path: clean, options: opts)
            c.onStatus = { [weak self] s in self?.setStatus(server.cmd, s) }
            c.onApplyEdit = { [weak self] e in self?.onApplyEdit(e) ?? false }
            c.onDiagnostics = { [weak self] url, list in
                self?.diagnostics[url] = list
                self?.onDiagnostics(url, list)
            }
            clients[key] = c
            client = c
            c.begin()
        }
        d.lsp = client
        client!.open(d, langId: langId)
    }

    /// server-settings.json changed: running servers get the new settings (gopls asks for them again; a server that only reads them at start needs a restart).
    func settingsChanged() {
        for (k, c) in clients {
            var o = ServerSettings.for(String(k.prefix { $0 != "\u{0}" }))
            if let ts = c.options["tsserver"] { o["tsserver"] = ts } // found at start, not a setting
            c.options = o
            c.notify("workspace/didChangeConfiguration", ["settings": o])
        }
    }

    func closed(_ d: Doc) {
        restricted.removeAll { $0.doc == nil || $0.doc === d }
        d.lsp?.close(d)
    }

    func shutdown() {
        clients.values.forEach { $0.stop() }
        clients = [:]
        restricted = []
        statuses = [:]
        diagnostics = [:]
    }
}

/// The URI a server sees for a file or folder: symlinks resolved all the way (/tmp -> /private/tmp), so a root and
/// the files under it always agree. Foundation's standardizing drops "/private", and gopls then puts the file outside its workspace.
func lspURI(_ url: URL) -> String {
    func real(_ p: String) -> String? {
        guard let r = realpath(p, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
    let path = real(url.path) ?? real(url.deletingLastPathComponent().path).map { $0 + "/" + url.lastPathComponent } ?? url.path // a file not saved yet: its folder
    return URL(fileURLWithPath: path, isDirectory: url.hasDirectoryPath).absoluteString
}

/// LIDE_LSP_PATH, when set, is the whole search path: no login shell, no extra directories.
func shellPath() -> [String] {
    if let o = ProcessInfo.processInfo.environment["LIDE_LSP_PATH"] { return o.split(separator: ":").map(String.init) }
    var dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
    p.arguments = ["-ilc", "echo __LIDE__$PATH"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    if (try? p.run()) != nil {
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        if let s = String(data: data, encoding: .utf8), let r = s.range(of: "__LIDE__") {
            dirs += s[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").map(String.init)
        }
    }
    return dirs + serverDirs
}

/// Where installers put servers that the shell PATH may miss. Fixed, absolute, searched after PATH (and still through sanitizePath).
let serverDirs = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/homebrew/opt/llvm/bin", "/usr/local/opt/llvm/bin"]
    + [".cargo/bin", "go/bin", ".local/bin", ".npm-global/bin", ".bun/bin", ".rbenv/shims", ".asdf/shims"].map { NSHomeDirectory() + "/" + $0 }

/// serverInfo.version as one short word: gopls sends its whole build info as JSON, others a plain string.
func shortVersion(_ v: String) -> String? {
    if v.hasPrefix("{"), let o = try? JSONSerialization.jsonObject(with: Data(v.utf8)) as? [String: Any] {
        return ((o["Main"] as? [String: Any])?["Version"] as? String) ?? o["Version"] as? String
    }
    let w = v.split(separator: " ").first.map(String.init) ?? v
    return w.isEmpty ? nil : String(w.prefix(40))
}
