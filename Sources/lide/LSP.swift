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
            var opts: [String: Any] = [:]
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

/// JSON-RPC client over stdio. Public methods and callbacks run on the main thread.
/// JSON encoding, pipe writes and the shadow texts live on one serial write queue; replies are decoded on the reader thread.
final class LSPClient {
    var onStatus: (LSPStatus) -> Void = { _ in }
    var onDiagnostics: (URL, [LSPDiagnostic]) -> Void = { _, _ in }
    var onApplyEdit: (LSPWorkspaceEdit) -> Bool = { _ in false }
    private(set) var status = LSPStatus.starting
    private(set) var resyncs = 0 // times the shadow disagreed with the real text
    private(set) var syncKind = 1 // 0 none, 1 full, 2 incremental
    private(set) var version: String? // from serverInfo in the initialize answer, shortened

    private struct Pending { let decode: (Any?) -> Any?; let done: (Any?) -> Void }
    private final class OpenDoc {
        let langId: String
        let text: () -> NSString?
        weak var doc: Doc?
        init(langId: String, text: @escaping () -> NSString?, doc: Doc?) { self.langId = langId; self.text = text; self.doc = doc }
    }

    let exe: String // full path of the server binary, as found on PATH
    private let args: [String], root: URL, path: [String], options: [String: Any]
    private(set) var failure: String? // why it is down: the server's answer to initialize, or how it exited
    private var lastError: String? // message of the latest error reply
    private var proc = Process()
    private var input = Pipe()
    private var gen = 0
    private var stopping = false
    private var restarts = 0
    private let wq = DispatchQueue(label: "lide.lsp.write")
    private var shadows: [String: LSPShadow] = [:] // wq only
    private let lock = NSLock()
    private var pending: [Int: Pending] = [:] // lock
    private var nextId = 0 // lock
    private var legend: [String] = []
    private var rangeTokens = false // server answers semanticTokens/range
    private var caps: [String: Any] = [:] // capabilities from initialize
    private var ready = false
    private var queued: [() -> Void] = []
    private var open: [String: OpenDoc] = [:]
    private var editSeq: [String: Int] = [:] // bumps on every edit, to drop answers about older text
    private var latest: [String: Int] = [:] // request kind -> id of the one we still want
    private var verifyWork: [String: DispatchWorkItem] = [:]

    init(exe: String, args: [String], root: URL, path: [String], options: [String: Any] = [:]) {
        self.exe = exe; self.args = args; self.root = root; self.path = path; self.options = options
        signal(SIGPIPE, SIG_IGN) // a dead server must not kill us on write
    }

    /// Start the server process. Separate from init so the owner can set callbacks first.
    func begin() { start() }

    private func setStatus(_ s: LSPStatus) { status = s; onStatus(s) }

    private func start() {
        gen += 1
        let g = gen
        ready = false
        setStatus(.starting)
        let p = Process(), inp = Pipe(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.currentDirectoryURL = root
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path.joined(separator: ":") // node-based servers need node on PATH
        env["GOTOOLCHAIN"] = "local" // never let go download and run another toolchain
        p.environment = env
        p.standardInput = inp
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        var frames = LSPFrames()
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return } // server exited
            for body in frames.feed(data) { self?.received(body, gen: g) } // parse here, off the main thread
            if frames.corrupt { h.readabilityHandler = nil; DispatchQueue.main.async { self?.corrupted(gen: g) } }
        }
        p.terminationHandler = { [weak self] _ in DispatchQueue.main.async { self?.exited(gen: g) } }
        proc = p
        input = inp
        do { try p.run() } catch { failure = error.localizedDescription; setStatus(.crashed); return }

        let tokenTypes = ["namespace", "type", "class", "enum", "interface", "struct", "typeParameter", "parameter",
                          "variable", "property", "enumMember", "event", "function", "method", "macro", "keyword",
                          "modifier", "comment", "string", "number", "regexp", "operator", "decorator"]
        let params: [String: Any] = [
            "processId": Int(getpid()),
            "rootUri": lspURI(root),
            "workspaceFolders": [["uri": lspURI(root), "name": root.lastPathComponent]],
            "initializationOptions": options.merging(["semanticTokens": true]) { a, _ in a },
            "capabilities": [
                "general": ["positionEncodings": ["utf-16"]],
                "workspace": ["configuration": true, "workspaceFolders": true, "workspaceEdit": ["documentChanges": true],
                              "applyEdit": true, "executeCommand": [:], "semanticTokens": ["refreshSupport": true], "symbol": ["symbolKind": ["valueSet": Array(1...26)]]],
                "textDocument": [
                    "synchronization": ["dynamicRegistration": false],
                    "publishDiagnostics": ["relatedInformation": false],
                    "definition": ["linkSupport": true],
                    "hover": ["contentFormat": ["markdown", "plaintext"]],
                    "completion": ["completionItem": ["snippetSupport": false, "documentationFormat": ["plaintext"]]],
                    "references": [:],
                    "codeAction": ["codeActionLiteralSupport": ["codeActionKind": ["valueSet": ["", "quickfix", "refactor", "refactor.extract", "refactor.inline", "refactor.rewrite", "source", "source.organizeImports", "source.fixAll"]]],
                                   "isPreferredSupport": true, "disabledSupport": true],
                    "rename": ["prepareSupport": false],
                    "documentSymbol": ["hierarchicalDocumentSymbolSupport": true],
                    "formatting": [:],
                    "signatureHelp": ["signatureInformation": ["documentationFormat": ["plaintext"], "parameterInformation": ["labelOffsetSupport": true]]],
                    "semanticTokens": [
                        "dynamicRegistration": false,
                        "requests": ["full": true, "range": true],
                        "tokenTypes": tokenTypes,
                        "tokenModifiers": ["declaration", "definition", "readonly", "static", "deprecated", "defaultLibrary"],
                        "formats": ["relative"],
                    ],
                ],
            ],
        ]
        request("initialize", params) { [weak self] res in
            guard let self, g == self.gen else { return }
            guard res["capabilities"] != nil else { // refused: say why, and do not restart into the same answer
                self.failure = self.lastError ?? "no answer to initialize"
                self.restarts = 1
                self.setStatus(.crashed)
                if self.proc.isRunning { self.proc.terminate() }
                return
            }
            self.failure = nil
            let caps = res["capabilities"] as? [String: Any]
            self.caps = caps ?? [:]
            self.version = ((res["serverInfo"] as? [String: Any])?["version"] as? String).flatMap(shortVersion)
            let provider = caps?["semanticTokensProvider"] as? [String: Any]
            self.legend = (provider?["legend"] as? [String: Any])?["tokenTypes"] as? [String] ?? []
            self.rangeTokens = (provider?["range"] as? Bool ?? (provider?["range"] is [String: Any]))
            let sync = caps?["textDocumentSync"]
            self.syncKind = (sync as? Int) ?? (sync as? [String: Any])?["change"] as? Int ?? 1
            self.notify("initialized", [:])
            self.ready = true
            self.setStatus(.ready)
            self.reopenAll()
            let q = self.queued
            self.queued = []
            q.forEach { $0() }
        }
    }

    /// After a restart: tell the new server about every open doc, using what the old one last knew.
    private func reopenAll() {
        for (uri, od) in open {
            wq.async {
                guard let s = self.shadows[uri] else { return }
                self.write(["jsonrpc": "2.0", "method": "textDocument/didOpen", "params": ["textDocument": [
                    "uri": uri, "languageId": od.langId, "version": s.version, "text": s.text as String,
                ]]], self.input.fileHandleForWriting)
            }
            if let d = od.doc { requestTokens(d) }
        }
    }

    /// Garbage on the wire: kill the server; the exit handler restarts it once.
    private func corrupted(gen g: Int) {
        guard g == gen, !stopping, proc.isRunning else { return }
        proc.terminate()
    }

    private func exited(gen g: Int) {
        guard g == gen, !stopping else { return }
        ready = false
        lock.lock(); pending = [:]; lock.unlock()
        latest = [:]
        if restarts < 1 {
            restarts += 1
            start()
        } else {
            queued = []
            if failure == nil { failure = "exited twice" }
            setStatus(.crashed)
        }
    }

    func stop() {
        stopping = true
        verifyWork.values.forEach { $0.cancel() }
        if proc.isRunning { proc.terminate() }
    }

    // MARK: documents

    private func whenReady(_ f: @escaping () -> Void) {
        if ready { f() } else if status != .crashed { queued.append(f) }
    }

    func open(_ d: Doc, langId: String? = nil) {
        guard let id = langId ?? d.lspId else { return }
        let text = d.textView.string as NSString // taken now, so edits queued after this line apply on top of it
        openDoc(url: d.url, langId: id, text: text, version: d.version, snapshot: { [weak d] in d.map { $0.textView.string as NSString } }, doc: d)
    }

    /// snapshot returns the real current text; it is used to check our shadow copy after a burst of edits.
    func openDoc(url: URL, langId: String, text: NSString, version: Int, snapshot: @escaping () -> NSString?, doc: Doc? = nil) {
        whenReady { [weak self] in
            guard let self else { return }
            let uri = lspURI(url)
            self.open[uri] = OpenDoc(langId: langId, text: snapshot, doc: doc)
            self.editSeq[uri] = 0
            self.wq.async {
                self.shadows[uri] = LSPShadow(text, version: version)
                self.write(["jsonrpc": "2.0", "method": "textDocument/didOpen", "params": ["textDocument": [
                    "uri": uri, "languageId": langId, "version": version, "text": text as String,
                ]]], self.input.fileHandleForWriting)
            }
            if let doc { self.requestTokens(doc) }
        }
    }

    /// One edit, as seen after it happened: editedRange is in the new text, delta is the length change, text is what now sits in editedRange.
    func edit(url: URL, editedRange: NSRange, delta: Int, text: String, version: Int) {
        whenReady { [weak self] in
            guard let self else { return }
            let uri = lspURI(url)
            guard self.open[uri] != nil else { return }
            self.editSeq[uri, default: 0] += 1
            let kind = self.syncKind
            let h = self.input.fileHandleForWriting
            self.wq.async {
                guard let s = self.shadows[uri], let range = s.applyEdit(edited: editedRange, delta: delta, text: text) else { return } // bad numbers: verify() will resync
                s.version = max(version, s.version + 1)
                if kind == 2 { self.sendChange(uri, s.version, ["range": ["start": ["line": range.start.line, "character": range.start.col], "end": ["line": range.end.line, "character": range.end.col]], "text": text], h) }
                else if kind == 1 { self.sendChange(uri, s.version, ["text": s.text as String], h) }
            }
            self.scheduleVerify(uri)
        }
    }

    private func fullSync(_ uri: String, _ text: NSString, _ version: Int, _ kind: Int) { // wq only
        guard let s = shadows[uri] else { return }
        s.reset(text)
        s.version = max(version, s.version + 1)
        if kind != 0 { sendChange(uri, s.version, ["text": text as String], input.fileHandleForWriting) }
    }

    private func sendChange(_ uri: String, _ version: Int, _ change: [String: Any], _ h: FileHandle) { // wq only
        write(["jsonrpc": "2.0", "method": "textDocument/didChange", "params": [
            "textDocument": ["uri": uri, "version": version], "contentChanges": [change],
        ]], h)
    }

    private func scheduleVerify(_ uri: String) {
        verifyWork[uri]?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.verify(uri) }
        verifyWork[uri] = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    /// After a burst: the shadow must equal the real text (length and hash). If not, send everything again.
    private func verify(_ uri: String) {
        guard ready, syncKind != 0, let text = open[uri]?.text() else { return }
        let kind = syncKind
        wq.async {
            guard let s = self.shadows[uri], s.text.length != text.length || lspHash(s.text) != lspHash(text) else { return }
            self.fullSync(uri, text, s.version, kind)
            DispatchQueue.main.async { self.resyncs += 1 }
        }
    }

    func close(_ d: Doc) { close(url: d.url) }

    func close(url: URL) {
        let uri = lspURI(url)
        whenReady { [weak self] in
            guard let self else { return }
            self.open[uri] = nil
            self.verifyWork[uri]?.cancel()
            self.verifyWork[uri] = nil
            self.wq.async {
                self.shadows[uri] = nil
                self.write(["jsonrpc": "2.0", "method": "textDocument/didClose", "params": ["textDocument": ["uri": uri]]], self.input.fileHandleForWriting)
            }
        }
    }

    func refreshTokens(_ d: Doc) { whenReady { [weak self, weak d] in if let self, let d { self.requestTokens(d) } } }

    /// Big files: ask only for the lines around the screen (gopls refuses whole files over 100 KB).
    private func requestTokens(_ d: Doc, retry: Int = 0) {
        guard !legend.isEmpty else { return }
        let v = d.version
        let length = (d.textView.string as NSString).length
        var params: [String: Any] = ["textDocument": ["uri": lspURI(d.url)]]
        var method = "textDocument/semanticTokens/full"
        var covers = NSRange(location: 0, length: length)
        if rangeTokens && length > 90_000 {
            covers = d.paintWindow()
            method = "textDocument/semanticTokens/range"
            params["range"] = ["start": d.position(covers.location), "end": d.position(NSMaxRange(covers))]
        }
        request(method, params, decode: { ($0 as? [String: Any])?["data"] as? [Int] }) { [weak self, weak d] data in
            guard let self, let d, d.version == v, let data else { return } // drop stale replies
            // sourcekit-lsp sometimes answers [] at first and sends no refresh (seen in renders; cause unknown).
            // ponytail: gives up after 1+2+4+8 s; basic colors until the next edit if the server is slower than that
            if data.isEmpty && length > 0 && retry < 4 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(1 << retry)) { [weak self, weak d] in
                    if let self, let d, d.version == v { self.requestTokens(d, retry: retry + 1) }
                }
                return
            }
            let t0 = Date()
            d.tokens = decodeTokens(data, lineStarts: d.starts, legend: self.legend, length: (d.textView.string as NSString).length)
            d.tokenRange = covers
            d.tokensVersion = v
            trace("  tokens decoded: \(d.tokens.count)", since: t0)
            LSPHub.shared.onTokens(d)
        }
    }

    // MARK: requests (line/col are LSP positions: UTF-16 columns)

    /// Locations of the definition. An older request of the same kind is cancelled; an answer after a newer edit is dropped.
    func definition(url: URL, line: Int, col: Int, done: @escaping ([LSPLocation]) -> Void) {
        docRequest("definition", "textDocument/definition", url, line, col, decode: LSPDecode.locations, done: done)
    }

    func hover(url: URL, line: Int, col: Int, done: @escaping (String?) -> Void) {
        docRequest("hover", "textDocument/hover", url, line, col, decode: LSPDecode.hover, done: done)
    }

    /// At most LSPDecode.maxCompletions items, sorted by sortText. If isIncomplete, ask again after the next keystroke.
    func completion(url: URL, line: Int, col: Int, trigger: String? = nil, done: @escaping (LSPCompletionList) -> Void) {
        let ctx: [String: Any] = trigger.map { ["triggerKind": 2, "triggerCharacter": $0] } ?? ["triggerKind": 1]
        docRequest("completion", "textDocument/completion", url, line, col, extra: ["context": ctx], decode: LSPDecode.completion, done: done)
    }

    func references(url: URL, line: Int, col: Int, done: @escaping ([LSPLocation]) -> Void) {
        docRequest("references", "textDocument/references", url, line, col, extra: ["context": ["includeDeclaration": true]], decode: LSPDecode.locations, done: done)
    }

    /// nil edit: the server refused (error says why) or had nothing to change.
    func rename(url: URL, line: Int, col: Int, to name: String, done: @escaping (LSPWorkspaceEdit?, _ error: String?) -> Void) {
        lastError = nil
        docRequest("rename", "textDocument/rename", url, line, col, extra: ["newName": name], decode: LSPDecode.workspaceEdit) { [weak self] e in done(e, self?.lastError) }
    }

    /// diagnostics: the raw objects the server published for that range (servers match quick fixes to them).
    func codeActions(url: URL, range: LSPRange, diagnostics: [[String: Any]], done: @escaping ([LSPCodeAction]) -> Void) {
        let r: [String: Any] = ["start": ["line": range.start.line, "character": range.start.col], "end": ["line": range.end.line, "character": range.end.col]]
        fileRequest("codeAction", "textDocument/codeAction", url, extra: ["range": r, "context": ["diagnostics": diagnostics, "triggerKind": 1]],
                    decode: LSPDecode.codeActions, done: done)
    }

    /// Runs a Command; the server may then send workspace/applyEdit (onApplyEdit). error: the error reply, if any.
    func executeCommand(_ cmd: [String: Any], done: @escaping (_ error: String?) -> Void = { _ in }) {
        guard let name = cmd["command"] as? String else { return }
        whenReady { [weak self] in
            guard let self else { return }
            self.lastError = nil
            var params: [String: Any] = ["command": name]
            if let a = cmd["arguments"] { params["arguments"] = a }
            self.request("workspace/executeCommand", params, decode: { $0 }) { [weak self] _ in done(self?.lastError) }
        }
    }

    /// Project-wide symbol search; an older search still running is cancelled.
    func workspaceSymbols(_ query: String, done: @escaping ([LSPWorkspaceSymbol]) -> Void) {
        whenReady { [weak self] in
            guard let self else { return }
            if let old = self.latest["workspaceSymbol"] { self.cancel(old) }
            var mine = 0
            mine = self.request("workspace/symbol", ["query": query], decode: LSPDecode.workspaceSymbols) { [weak self] r in
                guard let self, self.latest["workspaceSymbol"] == mine else { return }
                self.latest["workspaceSymbol"] = nil
                done(r)
            }
            self.latest["workspaceSymbol"] = mine
        }
    }

    func symbols(url: URL, done: @escaping ([LSPSymbol]) -> Void) {
        fileRequest("symbols", "textDocument/documentSymbol", url, decode: LSPDecode.symbols, done: done)
    }

    func formatting(url: URL, tabSize: Int, spaces: Bool, done: @escaping ([LSPTextEdit]) -> Void) {
        fileRequest("formatting", "textDocument/formatting", url, extra: ["options": ["tabSize": tabSize, "insertSpaces": spaces]], decode: LSPDecode.textEdits, done: done)
    }

    func signatureHelp(url: URL, line: Int, col: Int, done: @escaping (LSPSignature?) -> Void) {
        docRequest("signature", "textDocument/signatureHelp", url, line, col, decode: LSPDecode.signature, done: done)
    }

    /// A capability the server announced in initialize (true or an options object).
    func supports(_ key: String) -> Bool { caps[key] as? Bool ?? (caps[key] is [String: Any]) }
    var signatureTriggers: [String] { (caps["signatureHelpProvider"] as? [String: Any])?["triggerCharacters"] as? [String] ?? ["(", ","] }

    private func docRequest<T>(_ kind: String, _ method: String, _ url: URL, _ line: Int, _ col: Int, extra: [String: Any] = [:],
                               decode: @escaping (Any?) -> T, done: @escaping (T) -> Void) {
        fileRequest(kind, method, url, extra: extra.merging(["position": ["line": line, "character": col]]) { a, _ in a }, decode: decode, done: done)
    }

    /// An older request of the same kind is cancelled; an answer after a newer edit is dropped.
    private func fileRequest<T>(_ kind: String, _ method: String, _ url: URL, extra: [String: Any] = [:],
                                decode: @escaping (Any?) -> T, done: @escaping (T) -> Void) {
        whenReady { [weak self] in
            guard let self else { return }
            let uri = lspURI(url)
            guard self.open[uri] != nil else { return }
            if let old = self.latest[kind] { self.cancel(old) }
            let seq = self.editSeq[uri] ?? 0
            var params: [String: Any] = ["textDocument": ["uri": uri]]
            params.merge(extra) { a, _ in a }
            var mine = 0
            mine = self.request(method, params, decode: decode) { [weak self] r in
                guard let self, self.latest[kind] == mine else { return }
                self.latest[kind] = nil
                if self.editSeq[uri] ?? 0 == seq { done(r) }
            }
            self.latest[kind] = mine
        }
    }

    private func cancel(_ id: Int) {
        lock.lock(); pending[id] = nil; lock.unlock()
        notify("$/cancelRequest", ["id": id])
    }

    // MARK: wire

    @discardableResult
    private func request<T>(_ method: String, _ params: [String: Any], decode: @escaping (Any?) -> T, _ done: @escaping (T) -> Void) -> Int {
        lock.lock()
        nextId += 1
        let id = nextId
        pending[id] = Pending(decode: { decode($0) }, done: { done($0 as! T) })
        lock.unlock()
        send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        return id
    }

    private func request(_ method: String, _ params: [String: Any], _ done: @escaping ([String: Any]) -> Void) {
        request(method, params, decode: { $0 as? [String: Any] ?? [:] }, done)
    }

    private func notify(_ method: String, _ params: [String: Any]) {
        send(["jsonrpc": "2.0", "method": method, "params": params])
    }

    private func send(_ msg: [String: Any]) {
        let h = input.fileHandleForWriting
        wq.async { self.write(msg, h) }
    }

    private func write(_ msg: [String: Any], _ h: FileHandle) { // wq only
        let t0 = Date()
        guard let body = try? JSONSerialization.data(withJSONObject: msg) else { return }
        if body.count > 1_000_000 { trace("  lsp send \(body.count / 1024) KB encoded", since: t0) }
        try? h.write(contentsOf: lspFrame(body))
    }

    /// Reader thread. Decode here; hop to main only to deliver.
    private func received(_ body: Data, gen g: Int) {
        guard let msg = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return }
        if let method = msg["method"] as? String {
            if let id = msg["id"] {
                DispatchQueue.main.async { if g == self.gen { self.answer(method, id, msg["params"]) } }
            } else if method == "textDocument/publishDiagnostics", let (url, list) = LSPDecode.diagnostics(msg["params"]) {
                DispatchQueue.main.async { if g == self.gen { self.onDiagnostics(url, list) } }
            }
        } else if let id = msg["id"] as? Int {
            lock.lock(); let p = pending.removeValue(forKey: id); lock.unlock()
            guard let p else { return }
            if let err = msg["error"] {
                trace("  lsp error: \(err)")
                let m = (err as? [String: Any])?["message"] as? String ?? "\(err)"
                DispatchQueue.main.async { if g == self.gen { self.lastError = m } } // lands before done below
            }
            let r = p.decode(msg["result"])
            DispatchQueue.main.async { if g == self.gen { p.done(r) } }
        }
    }

    /// The server asks us something: answer so it doesn't wait forever.
    private func answer(_ method: String, _ id: Any, _ params: Any?) {
        var result: Any = NSNull()
        if method == "workspace/configuration", let items = (params as? [String: Any])?["items"] as? [Any] {
            result = items.map { _ in ["semanticTokens": true] }
        } else if method == "workspace/semanticTokens/refresh" { // the server's colors changed (spec); sourcekit-lsp was not seen sending it
            for od in open.values { if let d = od.doc { requestTokens(d) } }
        } else if method == "workspace/applyEdit" {
            let edit = LSPDecode.workspaceEdit((params as? [String: Any])?["edit"])
            result = ["applied": edit.map(onApplyEdit) ?? false]
        }
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }
}

/// serverInfo.version as one short word: gopls sends its whole build info as JSON, others a plain string.
func shortVersion(_ v: String) -> String? {
    if v.hasPrefix("{"), let o = try? JSONSerialization.jsonObject(with: Data(v.utf8)) as? [String: Any] {
        return ((o["Main"] as? [String: Any])?["Version"] as? String) ?? o["Version"] as? String
    }
    let w = v.split(separator: " ").first.map(String.init) ?? v
    return w.isEmpty ? nil : String(w.prefix(40))
}

// MARK: --lsp-check

private func lspWait(_ secs: Double, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(secs)
    while !cond() {
        if Date() > end { return false }
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    return true
}

/// Per language: a helper (declaration + use) appended to a scratch copy, and an error to type in later.
private func lspPlan(_ ext: String) -> (langId: String, server: (cmd: String, args: [String])?, name: String, helper: String, bad: String)? {
    switch ext {
    case "go":
        return ("go", nil, "lideCheckTarget", "\nfunc lideCheckTarget() int { return 1 }\n\nfunc lideCheckUse() int { return lideCheckTarget() }\n", "\nvar lideBad int = \"s\"\n")
    case "ts", "tsx", "mts", "cts":
        return (ext == "tsx" ? "typescriptreact" : "typescript", nil, "lideCheckTarget",
                "\nfunction lideCheckTarget(): number { return 1 }\n\nfunction lideCheckUse(): number { return lideCheckTarget() }\n", "\nconst lideBad: number = \"s\";\n")
    case "js", "jsx", "mjs", "cjs":
        return (ext == "jsx" ? "javascriptreact" : "javascript", nil, "lideCheckTarget",
                "\nfunction lideCheckTarget() { return 1 }\n\nfunction lideCheckUse() { return lideCheckTarget() }\n", "\nconst lideBad = ;\n")
    case "rs":
        return ("rust", nil, "lide_check_target",
                "\nfn lide_check_target() -> i32 { 1 }\n\nfn lide_check_use() -> i32 { lide_check_target() }\n", "\nfn lide_bad() { lide_check_target(1); }\n")
    default: return nil
    }
}

/// lide --lsp-check <file>: run every LSP feature against a scratch copy of the file, print one line each, exit non-zero on any FAIL. No window.
func lspCheck(_ path: String) -> Never {
    lspSelfTest()
    print("lspSelfTest: OK")
    let src = URL(fileURLWithPath: path).standardizedFileURL
    guard let orig = try? String(contentsOf: src, encoding: .utf8) else { print("can't read \(path)"); exit(1) }
    guard let plan = lspPlan(src.pathExtension.lowercased()) else { print("no language server known for .\(src.pathExtension)"); exit(0) }

    // scratch copy: the file plus its siblings and project markers; the user's files are never written
    let fm = FileManager.default
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-lsp-check-\(getpid())")
    try? fm.removeItem(at: scratch)
    try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
    func cleanup() { try? fm.removeItem(at: scratch) }
    let dir = src.deletingLastPathComponent()
    let markers = ["go.mod", "go.sum", "package.json", "tsconfig.json", "Cargo.toml"]
    // keep the file where it sits under the nearest project root (a crate wants src/main.rs, not main.rs next to Cargo.toml)
    var base = dir
    while base.path != "/", !markers.contains(where: { fm.fileExists(atPath: base.appendingPathComponent($0).path) }) { base = base.deletingLastPathComponent() }
    if base.path == "/" { base = dir }
    let rel = String(dir.path.dropFirst(base.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let into = rel.isEmpty ? scratch : scratch.appendingPathComponent(rel)
    try? fm.createDirectory(at: into, withIntermediateDirectories: true)
    let nm = base.appendingPathComponent("node_modules")
    if fm.fileExists(atPath: nm.path) { try? fm.createSymbolicLink(at: scratch.appendingPathComponent("node_modules"), withDestinationURL: nm) } // the project's own TypeScript, read only
    var up = base
    while up.path != "/" {
        for m in markers where fm.fileExists(atPath: up.appendingPathComponent(m).path) && !fm.fileExists(atPath: scratch.appendingPathComponent(m).path) {
            try? fm.copyItem(at: up.appendingPathComponent(m), to: scratch.appendingPathComponent(m))
        }
        up = up.deletingLastPathComponent()
    }
    for f in ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])) ?? []).prefix(100)
    where !f.lastPathComponent.hasPrefix(".") && f != src && !fm.fileExists(atPath: into.appendingPathComponent(f.lastPathComponent).path) {
        let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        if v?.isRegularFile == true, (v?.fileSize ?? 0) < 1_000_000 { try? fm.copyItem(at: f, to: into.appendingPathComponent(f.lastPathComponent)) }
    }
    if plan.langId == "go", !fm.fileExists(atPath: scratch.appendingPathComponent("go.mod").path) {
        try? "module lidecheck\n\ngo 1.21\n".write(to: scratch.appendingPathComponent("go.mod"), atomically: true, encoding: .utf8)
    }
    let url = into.appendingPathComponent(src.lastPathComponent)
    let text = orig + plan.helper
    try? text.write(to: url, atomically: true, encoding: .utf8)

    _ = NSApplication.shared
    let hub = LSPHub.shared
    hub.reset(root: scratch)
    LSPHub.trustForThisRun(scratch)
    let d = Doc(url: url, text: text)
    guard let server = plan.server ?? d.server else { print("no language server known for .\(src.pathExtension)"); cleanup(); exit(0) }
    var tokenCount: Int?
    hub.onTokens = { d in tokenCount = d.tokens.count }
    var diags: [LSPDiagnostic] = []
    hub.onDiagnostics = { u, list in if u.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path { diags = list } }
    hub.attach(d, server: plan.server, langId: plan.langId)
    hub.resolvePath()
    var fails = 0
    func report(_ feature: String, _ ok: Bool, _ detail: String) {
        print("\(feature): \(ok ? "OK" : "FAIL") \(detail)")
        if !ok { fails += 1 }
    }
    func finish() -> Never { hub.shutdown(); cleanup(); exit(fails > 0 ? 1 : 0) }

    guard lspWait(30, { hub.statuses[server.cmd] != nil && hub.statuses[server.cmd] != .starting }) else { print("FAIL timeout: \(server.cmd) never started"); fails += 1; finish() }
    switch hub.statuses[server.cmd]! {
    case .notFound: print("\(server.cmd) not found"); cleanup(); exit(0)
    case .crashed: print("FAIL \(server.cmd) crashed"); fails += 1; finish()
    default: break
    }
    guard let client = d.lsp else { print("FAIL no client"); fails += 1; finish() }

    let got = lspWait(30) { tokenCount != nil }
    report("semanticTokens", got && tokenCount! > 0, got ? "\(tokenCount!) tokens" : "no reply in 30 s")
    for (r, t) in d.tokens.prefix(5) { print("  \(t): \((text as NSString).substring(with: r))") }

    // incremental sync: type an error at the end of the file, then expect a diagnostic and no resync
    let at = (text as NSString).length
    d.textView.textStorage?.replaceCharacters(in: NSRange(location: at, length: 0), with: plan.bad)
    // no client.edit here: the Doc feeds every storage edit to its client itself (didProcessEditing)
    let plantedLine = LSPLineIndex(text as NSString).position(at).line + 1 // bad starts with a newline; errors already in the file do not count
    let isPlanted: (LSPDiagnostic) -> Bool = { $0.severity == 1 && $0.range.start.line >= plantedLine }
    var gotDiag = false
    for _ in 0..<6 where !gotDiag { // keep typing: rust-analyzer skips edits made while it still loads the workspace
        gotDiag = lspWait(5) { diags.contains(where: isPlanted) }
        if !gotDiag, let ts = d.textView.textStorage {
            ts.replaceCharacters(in: NSRange(location: ts.length, length: 0), with: " ")
            ts.replaceCharacters(in: NSRange(location: ts.length - 1, length: 1), with: "")
        }
    }
    let first = diags.first(where: isPlanted)
    report("diagnostics", gotDiag, gotDiag ? "\(diags.count) total, first error line \(first!.range.start.line + 1): \(first!.message.prefix(60))" : "no error published in 30 s")
    _ = lspWait(1.2) { false } // let the verify pass run
    report("incrementalSync", client.resyncs == 0, "syncKind=\(client.syncKind) resyncs=\(client.resyncs)")

    // symbol queries on the helper code (above the typed error, so positions are unchanged)
    let ns = text as NSString
    let idx = LSPLineIndex(ns)
    let declLine = idx.position(ns.range(of: plan.name).location).line
    let use = ns.range(of: plan.name + "()", options: .backwards)
    let onUse = idx.position(use.location + 2)

    var locs: [LSPLocation]?
    client.definition(url: url, line: onUse.line, col: onUse.col) { locs = $0 }
    let gotDef = lspWait(30) { locs != nil }
    let defOK = locs?.contains { $0.url.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path && $0.range.start.line == declLine } ?? false
    report("definition", gotDef && defOK, gotDef ? "\(locs!.count) location(s), want line \(declLine + 1)" : "no reply in 30 s")

    var hoverText: String?? = nil
    client.hover(url: url, line: onUse.line, col: onUse.col) { hoverText = .some($0) }
    let gotHover = lspWait(30) { hoverText != nil }
    let hv = hoverText ?? nil
    report("hover", gotHover && !(hv ?? "").isEmpty, gotHover ? "\((hv ?? "(none)").prefix(60).replacingOccurrences(of: "\n", with: " "))" : "no reply in 30 s")

    var comp: LSPCompletionList?
    let cp = idx.position(use.location + (plan.name as NSString).length - 3)
    client.completion(url: url, line: cp.line, col: cp.col) { comp = $0 }
    let gotComp = lspWait(30) { comp != nil }
    let hasName = comp?.items.contains { $0.label.contains(plan.name) } ?? false
    report("completion", gotComp && hasName, gotComp ? "\(comp!.items.count) items, incomplete=\(comp!.isIncomplete), has \(plan.name): \(hasName)" : "no reply in 30 s")
    finish()
}
