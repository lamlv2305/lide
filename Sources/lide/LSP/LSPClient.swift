import AppKit

/// JSON-RPC client over stdio. Public methods and callbacks run on the main thread.
/// JSON encoding, pipe writes and the shadow texts live on one serial write queue; replies are decoded on the reader thread.
final class LSPClient {
    var onStatus: (LSPStatus) -> Void = { _ in }
    var onDiagnostics: (URL, [LSPDiagnostic]) -> Void = { _, _ in }
    var onApplyEdit: (LSPWorkspaceEdit) -> Bool = { _ in false }
    private(set) var status = LSPStatus.starting
    var resyncs = 0 // times the shadow disagreed with the real text
    private(set) var syncKind = 1 // 0 none, 1 full, 2 incremental
    private(set) var version: String? // from serverInfo in the initialize answer, shortened

    struct Pending { let decode: (Any?) -> Any?; let done: (Any?) -> Void }
    final class OpenDoc {
        let langId: String
        let text: () -> NSString?
        weak var doc: Doc?
        init(langId: String, text: @escaping () -> NSString?, doc: Doc?) { self.langId = langId; self.text = text; self.doc = doc }
    }

    let exe: String // full path of the server binary, as found on PATH
    private let args: [String], root: URL, path: [String]
    var options: [String: Any] // initializationOptions; also the answer to workspace/configuration
    private(set) var failure: String? // why it is down: the server's answer to initialize, or how it exited
    var lastError: String? // message of the latest error reply
    private var proc = Process()
    var input = Pipe()
    var gen = 0
    private var stopping = false
    private var restarts = 0
    let wq = DispatchQueue(label: "lide.lsp.write")
    var shadows: [String: LSPShadow] = [:] // wq only
    let lock = NSLock()
    var pending: [Int: Pending] = [:] // lock
    var nextId = 0 // lock
    var legend: [String] = []
    var rangeTokens = false // server answers semanticTokens/range
    var caps: [String: Any] = [:] // capabilities from initialize
    var ready = false
    var queued: [() -> Void] = []
    var open: [String: OpenDoc] = [:]
    var editSeq: [String: Int] = [:] // bumps on every edit, to drop answers about older text
    var latest: [String: Int] = [:] // request kind -> id of the one we still want
    var verifyWork: [String: DispatchWorkItem] = [:]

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
                              "applyEdit": true, "executeCommand": [:], "semanticTokens": ["refreshSupport": true], "inlayHint": ["refreshSupport": true], "symbol": ["symbolKind": ["valueSet": Array(1...26)]]],
                "textDocument": [
                    "synchronization": ["dynamicRegistration": false],
                    "publishDiagnostics": ["relatedInformation": false],
                    "definition": ["linkSupport": true],
                    "hover": ["contentFormat": ["markdown", "plaintext"]],
                    "completion": ["completionItem": ["snippetSupport": false, "documentationFormat": ["plaintext"]]],
                    "references": [:],
                    "documentHighlight": [:],
                    "inlayHint": [:],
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

}
