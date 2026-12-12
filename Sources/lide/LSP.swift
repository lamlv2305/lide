import AppKit

/// Finds language servers, starts one per server binary, routes docs to them.
final class LSPHub {
    static let shared = LSPHub()
    var root: URL?
    var onTokens: (Doc) -> Void = { _ in }
    private var clients: [String: LSPClient] = [:]
    private var path: [String]?
    private var waiting: [Doc] = []

    /// An app started from Finder has no shell PATH, so ask the login shell once, off the main thread.
    func resolvePath(then done: @escaping () -> Void = {}) {
        DispatchQueue.global().async {
            let p = shellPath()
            DispatchQueue.main.async {
                self.path = p
                Ripgrep.dirs = p
                let w = self.waiting
                self.waiting = []
                w.forEach(self.attach)
                done()
            }
        }
    }

    /// Full path of a server binary; nil if missing or PATH isn't known yet.
    func find(_ cmd: String) -> String? {
        path?.lazy.map { $0 + "/" + cmd }.first(where: FileManager.default.isExecutableFile)
    }

    func reset(root: URL) {
        shutdown()
        self.root = root
    }

    func attach(_ d: Doc) {
        guard let server = d.lang?.server, let root else { return }
        guard let path else { waiting.append(d); return }
        var client = clients[server.cmd]
        if client == nil {
            guard let exe = find(server.cmd) else {
                FileHandle.standardError.write("lide: \(server.cmd) not found on PATH, using basic colors\n".data(using: .utf8)!)
                return
            }
            client = LSPClient(exe: exe, args: server.args, root: root, path: path)
            clients[server.cmd] = client
        }
        d.lsp = client
        client!.open(d)
    }

    func changed(_ d: Doc) { d.lsp?.change(d) }
    func closed(_ d: Doc) { d.lsp?.close(d) }

    func shutdown() {
        clients.values.forEach { $0.stop() }
        clients = [:]
    }
}

func shellPath() -> [String] {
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
    return dirs + ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/go/bin"]
}

/// Minimal JSON-RPC client over stdio. All state lives on the main thread.
final class LSPClient {
    private let proc = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buf = Data()
    private var nextId = 0
    private var pending: [Int: ([String: Any]) -> Void] = [:]
    private var legend: [String] = []
    private var rangeTokens = false // server answers semanticTokens/range
    private var ready = false
    private var queued: [() -> Void] = []

    init(exe: String, args: [String], root: URL, path: [String]) {
        proc.executableURL = URL(fileURLWithPath: exe)
        proc.arguments = args
        proc.currentDirectoryURL = root
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path.joined(separator: ":") // node-based servers need node on PATH
        proc.environment = env
        proc.standardInput = input
        proc.standardOutput = output
        proc.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return } // server exited
            self?.receive(data) // parse here, off the main thread; only this handler touches buf
        }
        do { try proc.run() } catch { return }

        let tokenTypes = ["namespace", "type", "class", "enum", "interface", "struct", "typeParameter", "parameter",
                          "variable", "property", "enumMember", "event", "function", "method", "macro", "keyword",
                          "modifier", "comment", "string", "number", "regexp", "operator", "decorator"]
        let params: [String: Any] = [
            "processId": Int(getpid()),
            "rootUri": root.absoluteString,
            "workspaceFolders": [["uri": root.absoluteString, "name": root.lastPathComponent]],
            "initializationOptions": ["semanticTokens": true],
            "capabilities": [
                "workspace": ["configuration": true, "workspaceFolders": true],
                "textDocument": [
                    "synchronization": ["dynamicRegistration": false],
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
            guard let self else { return }
            let provider = (res["capabilities"] as? [String: Any])?["semanticTokensProvider"] as? [String: Any]
            self.legend = (provider?["legend"] as? [String: Any])?["tokenTypes"] as? [String] ?? []
            self.rangeTokens = (provider?["range"] as? Bool ?? (provider?["range"] is [String: Any]))
            self.notify("initialized", [:])
            self.ready = true
            let q = self.queued
            self.queued = []
            q.forEach { $0() }
        }
    }

    func stop() { if proc.isRunning { proc.terminate() } }

    // MARK: documents

    private func whenReady(_ f: @escaping () -> Void) { ready ? f() : queued.append(f) }

    func open(_ d: Doc) {
        whenReady { [weak self, weak d] in
            guard let self, let d, let lang = d.lang else { return }
            self.notify("textDocument/didOpen", ["textDocument": [
                "uri": d.url.absoluteString, "languageId": lang.lspId, "version": d.version, "text": d.textView.string,
            ]])
            self.requestTokens(d)
        }
    }

    func change(_ d: Doc) {
        whenReady { [weak self, weak d] in
            guard let self, let d else { return }
            let t0 = Date()
            defer { trace("  didChange sent", since: t0) }
            self.notify("textDocument/didChange", [
                "textDocument": ["uri": d.url.absoluteString, "version": d.version],
                "contentChanges": [["text": d.textView.string]], // ponytail: full-text sync; send ranges if big files lag
            ])
            self.requestTokens(d)
        }
    }

    func close(_ d: Doc) {
        let uri = d.url.absoluteString
        whenReady { [weak self] in self?.notify("textDocument/didClose", ["textDocument": ["uri": uri]]) }
    }

    func refreshTokens(_ d: Doc) { whenReady { [weak self, weak d] in if let self, let d { self.requestTokens(d) } } }

    /// Big files: ask only for the lines around the screen (gopls refuses whole files over 100 KB).
    private func requestTokens(_ d: Doc) {
        guard !legend.isEmpty else { return }
        let v = d.version
        let length = (d.textView.string as NSString).length
        var params: [String: Any] = ["textDocument": ["uri": d.url.absoluteString]]
        var method = "textDocument/semanticTokens/full"
        var covers = NSRange(location: 0, length: length)
        if rangeTokens && length > 90_000 {
            covers = d.paintWindow()
            method = "textDocument/semanticTokens/range"
            params["range"] = ["start": d.position(covers.location), "end": d.position(NSMaxRange(covers))]
        }
        request(method, params) { [weak self, weak d] res in
            guard let self, let d, d.version == v, let data = res["data"] as? [Int] else { return } // drop stale replies
            let t0 = Date()
            d.tokens = decodeTokens(data, lineStarts: d.starts, legend: self.legend, length: (d.textView.string as NSString).length)
            d.tokenRange = covers
            d.tokensVersion = v
            trace("  tokens decoded: \(d.tokens.count)", since: t0)
            LSPHub.shared.onTokens(d)
        }
    }

    // MARK: wire

    private func request(_ method: String, _ params: [String: Any], _ done: @escaping ([String: Any]) -> Void) {
        nextId += 1
        pending[nextId] = done
        send(["jsonrpc": "2.0", "id": nextId, "method": method, "params": params])
    }

    private func notify(_ method: String, _ params: [String: Any]) {
        send(["jsonrpc": "2.0", "method": method, "params": params])
    }

    private func send(_ msg: [String: Any]) {
        let t0 = Date()
        guard proc.isRunning, let body = try? JSONSerialization.data(withJSONObject: msg) else { return }
        if body.count > 1_000_000 { trace("  lsp send \(body.count / 1024) KB encoded", since: t0) }
        // Content-Length counts bytes, not characters
        try? input.fileHandleForWriting.write(contentsOf: "Content-Length: \(body.count)\r\n\r\n".data(using: .utf8)! + body)
    }

    private func receive(_ data: Data) {
        buf.append(data)
        let sep = Data("\r\n\r\n".utf8)
        while let h = buf.range(of: sep) {
            let header = String(decoding: buf[buf.startIndex..<h.lowerBound], as: UTF8.self)
            guard let lenLine = header.split(separator: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }),
                  let len = Int(lenLine.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) else {
                buf.removeSubrange(buf.startIndex..<h.upperBound)
                continue
            }
            guard buf.distance(from: h.upperBound, to: buf.endIndex) >= len else { return } // wait for the rest
            let end = buf.index(h.upperBound, offsetBy: len)
            let body = buf[h.upperBound..<end]
            buf = Data(buf[end...])
            if let msg = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                DispatchQueue.main.async { self.handle(msg) }
            }
        }
    }

    private func handle(_ msg: [String: Any]) {
        if let method = msg["method"] as? String, let id = msg["id"] {
            // server asks us something: answer so it doesn't wait forever
            var result: Any = NSNull()
            if method == "workspace/configuration", let items = (msg["params"] as? [String: Any])?["items"] as? [Any] {
                result = items.map { _ in ["semanticTokens": true] }
            }
            send(["jsonrpc": "2.0", "id": id, "result": result])
        } else if let id = msg["id"] as? Int, let done = pending.removeValue(forKey: id) {
            if let err = msg["error"] { trace("  lsp error: \(err)") }
            done(msg["result"] as? [String: Any] ?? [:])
        }
    }
}

/// lide --lsp-check <file>: start the server, print tokens, exit. No window.
func lspCheck(_ path: String) -> Never {
    let url = URL(fileURLWithPath: path).standardizedFileURL
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { print("can't read \(path)"); exit(1) }
    var root = url.deletingLastPathComponent()
    while root.path != "/", !["go.mod", "package.json", ".git"].contains(where: { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }) {
        root = root.deletingLastPathComponent()
    }
    let hub = LSPHub.shared
    hub.reset(root: root.path == "/" ? url.deletingLastPathComponent() : root)
    let d = Doc(url: url, text: text)
    hub.onTokens = { d in
        print("tokens: \(d.tokens.count)")
        let ns = d.textView.string as NSString
        for (r, t) in d.tokens.prefix(10) { print("  \(t): \(ns.substring(with: r))") }
        hub.shutdown()
        exit(d.tokens.isEmpty ? 3 : 0)
    }
    hub.attach(d)
    hub.resolvePath()
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { print("timeout: no tokens"); hub.shutdown(); exit(2) }
    _ = NSApplication.shared
    RunLoop.main.run() // AppKit views need a real run loop, not dispatchMain
    exit(0)
}
