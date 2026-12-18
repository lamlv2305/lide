import AppKit

extension LSPClient {
    // MARK: requests (line/col are LSP positions: UTF-16 columns)

    /// Locations of the definition. An older request of the same kind is cancelled; an answer after a newer edit is dropped.
    /// kind: "link" for the Cmd-hover probe, so it never cancels a real go to definition.
    func definition(url: URL, line: Int, col: Int, kind: String = "definition", done: @escaping ([LSPLocation]) -> Void) {
        docRequest(kind, "textDocument/definition", url, line, col, decode: LSPDecode.locations, done: done)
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

    func inlayHints(url: URL, range: LSPRange, done: @escaping ([LSPInlayHint]) -> Void) {
        let r: [String: Any] = ["start": ["line": range.start.line, "character": range.start.col], "end": ["line": range.end.line, "character": range.end.col]]
        fileRequest("inlayHint", "textDocument/inlayHint", url, extra: ["range": r], decode: LSPDecode.inlayHints, done: done)
    }

    /// The other places of the name at the position, in this file.
    func documentHighlight(url: URL, line: Int, col: Int, done: @escaping ([LSPRange]) -> Void) {
        docRequest("highlight", "textDocument/documentHighlight", url, line, col, decode: LSPDecode.highlights, done: done)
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
                // completion answers stay useful after more typing: the list is filtered by what is typed when it lands
                if self.editSeq[uri] ?? 0 == seq || kind == "completion" { done(r) }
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
    func request<T>(_ method: String, _ params: [String: Any], decode: @escaping (Any?) -> T, _ done: @escaping (T) -> Void) -> Int {
        lock.lock()
        nextId += 1
        let id = nextId
        pending[id] = Pending(decode: { decode($0) }, done: { done($0 as! T) })
        lock.unlock()
        send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        return id
    }

    func request(_ method: String, _ params: [String: Any], _ done: @escaping ([String: Any]) -> Void) {
        request(method, params, decode: { $0 as? [String: Any] ?? [:] }, done)
    }

    func notify(_ method: String, _ params: [String: Any]) {
        send(["jsonrpc": "2.0", "method": method, "params": params])
    }

    private func send(_ msg: [String: Any]) {
        let h = input.fileHandleForWriting
        wq.async { self.write(msg, h) }
    }

    func write(_ msg: [String: Any], _ h: FileHandle) { // wq only
        let t0 = Date()
        guard let body = try? JSONSerialization.data(withJSONObject: msg) else { return }
        if body.count > 1_000_000 { trace("  lsp send \(body.count / 1024) KB encoded", since: t0) }
        try? h.write(contentsOf: lspFrame(body))
    }

    /// Reader thread. Decode here; hop to main only to deliver.
    func received(_ body: Data, gen g: Int) {
        guard let msg = FastJSON.parse(body) as? [String: Any] else { return } // yyjson: 3x faster on a 1.5 MB completion list (--bench-json)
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
            result = items.map { _ in self.options.merging(["semanticTokens": true]) { a, _ in a } } // same settings as at start: gopls reads both
        } else if method == "workspace/semanticTokens/refresh" || method == "workspace/inlayHint/refresh" { // new tokens bring new hints (onTokens) // the server's colors changed (spec); sourcekit-lsp was not seen sending it
            for od in open.values { if let d = od.doc { requestTokens(d) } }
        } else if method == "workspace/applyEdit" {
            let edit = LSPDecode.workspaceEdit((params as? [String: Any])?["edit"])
            result = ["applied": edit.map(onApplyEdit) ?? false]
        }
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }
}
