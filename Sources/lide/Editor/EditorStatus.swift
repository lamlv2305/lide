import AppKit

extension EditorArea {
    // MARK: status

    func statusInfo() -> StatusInfo {
        guard let d = current else { return StatusInfo() }
        let caret = d.textView.selectedRange().location
        let p = d.position(caret)
        var lsp = "", look = StatusInfo.LSPLook.none
        if !d.large, let st = LSPHub.shared.status(for: d) {
            switch st {
            case .restricted: lsp = "Restricted"
            case .server(let s):
                let cmd = d.server?.cmd ?? "", name = (cmd as NSString).lastPathComponent // a user server may be a full path
                switch s {
                case .ready: lsp = name; look = .ready
                case .starting: lsp = name + ": starting"; look = .busy
                case .notFound: lsp = name + ": not found"; look = .bad
                case .crashed: lsp = name + (LSPHub.shared.failure(for: cmd, at: d.url) == "exited twice" ? ": crashed" : ": failed"); look = .bad
                }
            }
        }
        // Col counts a tab as the columns it covers, like VS Code; on a huge line just the character offset
        let ch = p["character"] ?? 0, lineStart = caret - ch
        let col = ch <= 10_000 ? Indent.column(d.ns, from: lineStart, to: caret, tab: Prefs.tabSize) : ch
        let sel = d.textView.selectedRanges.map(\.rangeValue)
        return StatusInfo(errors: d.diagCounts.errors, warnings: d.diagCounts.warnings, line: (p["line"] ?? 0) + 1, col: col + 1,
                          lang: d.viewer.map { Viewer.info($0, d.url) } ?? d.langName, lsp: lsp, lspLook: look,
                          selected: sel.reduce(0) { $0 + $1.length }, cursors: sel.count + ((d.textView as? EditorTextView)?.extraCarets.count ?? 0),
                          indent: d.usesTabs ? "Tab Size: \(Prefs.tabSize)" : "Spaces: \(d.indentStep)",
                          encoding: d.hasBOM ? "UTF-8 with BOM" : "UTF-8", eol: d.crlf ? "CRLF" : "LF")
    }

    func emitStatus() { onStatus?(statusInfo()) }

    /// Click on the language or LSP item: which server this file uses, where its binary lives, and what to do about it.
    func lspMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        func info(_ s: String) { let i = NSMenuItem(title: s, action: nil, keyEquivalent: ""); i.isEnabled = false; m.addItem(i) }
        guard let d = current else { return m }
        let hub = LSPHub.shared, home = NSHomeDirectory()
        func short(_ p: String) -> String { p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p }
        if let cmd = d.server?.cmd {
            if d.large { info("\(cmd): off, the file is over \(Doc.largeBytes >> 20) MB") }
            else if d.readOnlyReason != nil { info("\(cmd): off, the file is read-only") }
            else {
                switch hub.status(for: d) {
                case .restricted?: info("\(cmd): not started, this folder is not trusted")
                case nil: info("\(cmd): not started")
                case .server(let s)?:
                    let word = switch s { case .ready: "running"; case .starting: "starting"; case .notFound: "not found on PATH"; case .crashed: "crashed" }
                    info("\(cmd): \(word)" + (hub.version(for: cmd, at: d.url).map { " (\($0))" } ?? ""))
                    if s == .crashed, let why = hub.failure(for: cmd, at: d.url) { info(why.count > 90 ? String(why.prefix(90)) + "…" : why) }
                    if let exe = hub.exe(for: cmd, at: d.url) ?? hub.find(cmd) {
                        info("Binary: " + short(exe))
                        let real = URL(fileURLWithPath: exe).resolvingSymlinksInPath().path
                        if real != exe { info("Links to: " + short(real)) }
                        if let root = hub.folder(for: d.url) ?? hub.root { info("Workspace: " + short(root.path)) }
                        m.addItem(.separator())
                        m.addItem(ActionItem("Copy Binary Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(exe, forType: .string) })
                        m.addItem(ActionItem("Restart \(cmd)") { [weak self] in self?.restartServer(cmd) })
                    }
                }
            }
        } else {
            info("No language server for \(d.langName)")
        }
        m.addItem(.separator())
        let pick = NSMenu()
        let auto = Lang(d.url)
        let a = ActionItem("Auto Detect (\(auto.map(languageName) ?? "Plain Text"))") { [weak self, weak d] in if let d { self?.setLanguage(d, auto) } }
        pick.addItem(a)
        pick.addItem(.separator())
        for l in [Lang?.none] + Lang.allCases.map(Optional.some) {
            let i = ActionItem(l.map(languageName) ?? "Plain Text") { [weak self, weak d] in if let d { self?.setLanguage(d, l) } }
            i.state = d.lang == l ? .on : .off
            pick.addItem(i)
        }
        let langItem = NSMenuItem(title: "Change Language", action: nil, keyEquivalent: "")
        langItem.submenu = pick
        m.addItem(langItem)
        m.addItem(ActionItem("Language Servers…") { [weak self] in self?.onShowServers() })
        return m
    }

    /// Caret to a line and a column as the status bar counts it (a tab is its width); both 1-based and clamped.
    func goTo(line: Int, column: Int) {
        guard let d = current else { return }
        pushNav()
        whenLoaded(d) { [weak d] in
            guard let d else { return }
            let starts = d.starts, ns = d.ns, i = min(max(line - 1, 0), starts.count - 1)
            let end = i + 1 < starts.count ? starts[i + 1] : ns.length
            var at = starts[i], col = 0
            while at < end, col < column - 1, ns.character(at: at) != 10, ns.character(at: at) != 13 {
                col = ns.character(at: at) == 9 ? col + Prefs.tabSize - col % Prefs.tabSize : col + 1
                at += 1
            }
            let r = NSRange(location: at, length: 0)
            d.textView.setSelectedRange(r)
            d.textView.scrollRangeToVisible(r)
            d.textView.window?.makeFirstResponder(d.textView)
        }
    }

    /// Whole-file rewrites (line endings, indentation) need a doc we may edit as a whole; same rule as Replace.
    private func rewrite(_ d: Doc, _ text: String, flag: @escaping (Doc) -> Void, undoFlag: @escaping (Doc) -> Void) {
        let p = d.position(d.textView.selectedRange().location)
        // registered before the text edit so undo runs it after the text is back (applyFont looks at the text)
        func undoable(_ set: @escaping (Doc) -> Void, _ back: @escaping (Doc) -> Void) {
            d.undo.registerUndo(withTarget: d) { [weak self] d in set(d); d.applyFont(); self?.emitStatus(); undoable(back, set) }
        }
        undoable(undoFlag, flag)
        d.textView.insertText(text, replacementRange: NSRange(location: 0, length: d.ns.length)) // one edit, one undo step
        flag(d)
        let starts = d.starts, line = min(p["line"] ?? 0, starts.count - 1)
        let end = line + 1 < starts.count ? starts[line + 1] : d.ns.length
        let at = min(starts[line] + (p["character"] ?? 0), end) // same line, column clamped
        d.textView.setSelectedRange(NSRange(location: at, length: 0))
        d.textView.scrollRangeToVisible(NSRange(location: at, length: 0))
        d.applyFont()
        emitStatus()
    }

    /// Convert every line break to LF or CRLF; later typing and pasting follow.
    func setLineEndings(_ d: Doc, crlf: Bool) {
        guard d.loaded, !d.large, d.readOnlyReason == nil, d.crlf != crlf || (d.ns as String).contains(crlf ? "\n" : "\r\n") else { return }
        let lf = (d.ns as String).replacingOccurrences(of: "\r\n", with: "\n")
        let was = d.crlf
        d.crlf = crlf // insertText turns the \n into the new ending
        rewrite(d, lf, flag: { $0.crlf = crlf }, undoFlag: { $0.crlf = was })
    }

    /// Leading whitespace of every line as tabs (plus spaces past the last tab stop) or as spaces, by tab size columns.
    func convertIndentation(_ d: Doc, toTabs: Bool) {
        guard d.loaded, !d.large, d.readOnlyReason == nil else { return }
        let ns = d.ns, tab = Prefs.tabSize
        var out = "", i = 0
        while i < ns.length {
            let r = ns.lineRange(for: NSRange(location: i, length: 0))
            var j = r.location
            while j < NSMaxRange(r), ns.character(at: j) == 32 || ns.character(at: j) == 9 { j += 1 }
            let cols = Indent.column(ns, from: r.location, to: j, tab: tab)
            out += toTabs ? String(repeating: "\t", count: cols / tab) + String(repeating: " ", count: cols % tab) : String(repeating: " ", count: cols)
            out += ns.substring(with: NSRange(location: j, length: NSMaxRange(r) - j))
            i = NSMaxRange(r)
        }
        let was = d.indentOverride, now = (tabs: toTabs, step: d.indentStep)
        let changed = out != ns as String
        if changed { rewrite(d, out, flag: { $0.indentOverride = now }, undoFlag: { $0.indentOverride = was }) }
        else { setIndent(d, tabs: toTabs, step: d.indentStep) }
    }

    /// This file only: indent with tabs or with step spaces. nil: back to detection and settings.
    func setIndent(_ d: Doc, tabs: Bool?, step: Int = 4) {
        d.indentOverride = tabs.map { ($0, step) }
        d.applyFont()
        emitStatus()
    }

    /// Change how this file is colored and which server it gets. nil: plain text.
    func setLanguage(_ d: Doc, _ l: Lang?) {
        guard d.lang != l else { return }
        LSPHub.shared.closed(d)
        d.lsp = nil
        diagnostics(d.url, [])
        d.tokens = []
        d.lang = l
        d.syntax.reset()
        if let lm = d.textView.layoutManager { lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: d.ns.length)) }
        d.painted = NSRange(location: 0, length: 0)
        d.applyFont() // the language's default indent
        if d.hasGrammar { d.startSyntax { [weak self, weak d] in if let self, let d { self.paint(d) } } } else { paint(d) }
        if d.loaded && !d.large && d.readOnlyReason == nil && !Bench.active { LSPHub.shared.attach(d) }
        emitStatus()
    }

    func indentMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        guard let d = current else { return m }
        let editable = d.loaded && !d.large && d.readOnlyReason == nil
        func add(_ t: String, on: Bool = false, enabled: Bool = true, _ f: @escaping () -> Void) {
            let i = ActionItem(t, f); i.state = on ? .on : .off; i.isEnabled = enabled; m.addItem(i)
        }
        add("Indent Using Tabs", on: d.usesTabs) { [weak self] in self?.setIndent(d, tabs: true, step: d.indentStep) }
        for n in [2, 4, 8] { add("Indent Using \(n) Spaces", on: !d.usesTabs && d.indentStep == n) { [weak self] in self?.setIndent(d, tabs: false, step: n) } }
        add("Detect Indentation from Content", on: d.indentOverride == nil) { [weak self] in self?.setIndent(d, tabs: nil) }
        m.addItem(.separator())
        for n in [2, 4, 8] { add("Tab Display Size: \(n)", on: Prefs.tabSize == n) { [weak self] in Prefs.tabSize = n; self?.applyFont() } }
        m.addItem(.separator())
        add("Convert Indentation to Tabs", enabled: editable) { [weak self] in self?.convertIndentation(d, toTabs: true) }
        add("Convert Indentation to Spaces", enabled: editable) { [weak self] in self?.convertIndentation(d, toTabs: false) }
        return m
    }

    func eolMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        guard let d = current else { return m }
        let editable = d.loaded && !d.large && d.readOnlyReason == nil
        for (t, crlf) in [("LF (macOS, Linux)", false), ("CRLF (Windows)", true)] {
            let i = ActionItem(t) { [weak self] in self?.setLineEndings(d, crlf: crlf) }
            i.state = d.crlf == crlf ? .on : .off
            i.isEnabled = editable
            m.addItem(i)
        }
        return m
    }

    /// servers.json changed: docs whose server is now a different one move to it.
    func userServersChanged() {
        for d in docs where d.loaded && !d.large && d.readOnlyReason == nil {
            guard d.lsp == nil || d.lsp !== d.server.flatMap({ LSPHub.shared.client($0.cmd, for: d.url) }) else { continue }
            LSPHub.shared.closed(d)
            d.lsp = nil
            diagnostics(d.url, [])
            LSPHub.shared.attach(d)
        }
        emitStatus()
    }

    /// Fresh server process for every open doc that uses cmd.
    func restartServer(_ cmd: String) {
        let running = LSPHub.shared.clients(of: cmd) // every folder's
        let users = docs.filter { d in d.server?.cmd == cmd || running.contains { $0 === d.lsp } }
        users.forEach { LSPHub.shared.closed($0) } // a doc may sit on another server (the pick changed): close it there
        LSPHub.shared.restart(cmd, files: users.map(\.url))
        for d in users {
            d.lsp = nil
            diagnostics(d.url, [])
            if !d.large && d.readOnlyReason == nil { LSPHub.shared.attach(d) }
        }
        emitStatus()
    }
}
