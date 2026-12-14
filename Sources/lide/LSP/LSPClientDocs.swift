import AppKit

extension LSPClient {
    // MARK: documents

    func whenReady(_ f: @escaping () -> Void) {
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
    func requestTokens(_ d: Doc, retry: Int = 0) {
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
}
