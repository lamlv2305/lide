import AppKit

// Find references, rename, symbols in the file, formatting, the problems list and signature help.
// Like the rest of the LSP glue: async, and a reply is dropped when the doc changed meanwhile.

extension EditorArea {
    /// The current doc and the LSP position of its caret, when a server can answer.
    func lspTarget() -> (d: Doc, c: LSPClient, line: Int, col: Int)? {
        guard let d = current, d.loaded, !d.large, d.readOnlyReason == nil, let c = d.lsp else { return nil }
        let p = d.position(min(d.textView.selectedRange().location, d.ns.length))
        return (d, c, p["line"] ?? 0, p["character"] ?? 0)
    }

    /// Server edits as one undo step; the caret follows.
    @discardableResult
    func applyLSPEdits(_ d: Doc, _ edits: [LSPTextEdit]) -> Bool {
        let e = edits.map { (d.nsRange($0.range), $0.newText) }
        let sel = d.textView.selectedRange()
        guard applyEdits(d.textView, e) else { return false }
        let sorted = e.enumerated().sorted { ($0.element.0.location, $0.offset) < ($1.element.0.location, $1.offset) }.map(\.element)
        let a = mapOffset(sel.location, sorted)
        d.textView.setSelectedRange(NSRange(location: a, length: max(0, mapOffset(NSMaxRange(sel), sorted) - a)))
        return true
    }

    /// Select a range in an open doc and bring it into view.
    func reveal(_ d: Doc, _ r: LSPRange) {
        jump(to: LSPLocation(url: d.url, range: r))
    }

    // MARK: rename

    func applyRename(_ edit: LSPWorkspaceEdit?, error: String?) {
        guard let edit, edit.changes.contains(where: { !$0.edits.isEmpty }) else { alert(error.map { "Can't rename: \($0)" } ?? "Nothing to rename here."); return }
        if !applyWorkspaceEdit(edit) { alert("This rename also creates, moves or deletes files, which lide can't do. Nothing was changed.") }
    }

    /// Files not open yet open as background tabs; every file is left unsaved for review (undo works per file).
    /// False, and nothing changed, when the edit also creates, moves or deletes files.
    @discardableResult
    func applyWorkspaceEdit(_ edit: LSPWorkspaceEdit) -> Bool {
        guard edit.fileOps == 0 else { return false }
        for (url, edits) in edit.changes where !edits.isEmpty {
            guard let d = docs.first(where: { sameFile($0.url, url) }) ?? open(url, show: false) else { continue }
            whenLoaded(d) { [weak self, weak d] in if let self, let d { self.applyLSPEdits(d, edits) } }
        }
        return true
    }

    /// A quick fix or refactor: its edit, then its command (which may send more edits through workspace/applyEdit).
    func run(_ a: LSPCodeAction, on c: LSPClient) {
        if let e = a.edit, !applyWorkspaceEdit(e) { alert("\"\(a.title)\" also creates, moves or deletes files, which lide can't do. Nothing was changed."); return }
        if let cmd = a.command { c.executeCommand(cmd) { err in if let err { alert("\(a.title) failed: \(err)") } } }
    }

    // MARK: formatting

    func canFormat(_ d: Doc) -> Bool { d.loaded && !d.large && d.readOnlyReason == nil && d.lsp?.supports("documentFormattingProvider") == true }

    /// then runs after the edits, or when there is nothing to do; not when the reply is dropped (the text changed).
    func formatDocument(_ d: Doc, then: (() -> Void)? = nil) {
        guard canFormat(d), let c = d.lsp else { then?(); return }
        let ver = d.version
        c.formatting(url: d.url, tabSize: d.indentStep, spaces: !d.usesTabs) { [weak self, weak d] edits in
            guard let self, let d else { return }
            if d.version == ver, !edits.isEmpty { self.applyLSPEdits(d, edits) }
            then?()
        }
    }

    func formatCurrent() {
        guard let d = current else { return }
        if canFormat(d) { formatDocument(d) } else { NSSound.beep() }
    }

    // MARK: problems

    func problemsFor(_ d: Doc) -> [LSPDiagnostic] { problems.first { sameFile($0.key, d.url) }?.value ?? [] }

    /// Every diagnostic the servers published: errors first, then by file and line.
    func allProblems() -> [(url: URL, diag: LSPDiagnostic)] {
        problems.flatMap { u, list in list.map { (u, $0) } }.sorted {
            ($0.diag.severity, $0.url.path, $0.diag.range.start.line, $0.diag.range.start.col) < ($1.diag.severity, $1.url.path, $1.diag.range.start.line, $1.diag.range.start.col)
        }
    }

    /// F8 / Shift-F8: the next problem after the caret in this file (wrapping), selected, its message shown.
    func nextProblem(forward: Bool) {
        guard let d = current else { return }
        let marks = problemsFor(d).map { (d.nsRange($0.range), $0) }.sorted { $0.0.location < $1.0.location }
        guard !marks.isEmpty else { NSSound.beep(); return }
        let caret = d.textView.selectedRange().location
        let pick = forward ? marks.first { $0.0.location > caret } ?? marks[0] : marks.last { $0.0.location < caret } ?? marks[marks.count - 1]
        d.textView.setSelectedRange(pick.0)
        d.textView.scrollRangeToVisible(pick.0)
        closeHover()
        presentHover(pick.1.message, at: pick.0.location, d)
    }

    // MARK: signature help

    /// After typing a trigger character, or on any change while the hint is open (the active parameter moves, or the call ends).
    func signatureAfterEdit(_ d: Doc) {
        guard let c = d.lsp, c.supports("signatureHelpProvider") else { return }
        let caret = d.textView.selectedRange().location
        guard caret > 0 else { return }
        let typed = d.ns.substring(with: NSRange(location: caret - 1, length: 1))
        if ui.sig != nil || c.signatureTriggers.contains(typed) { requestSignature(d) }
    }

    func requestSignature(_ d: Doc) {
        guard d === current, !d.large, let c = d.lsp else { return }
        let caret = d.textView.selectedRange().location, p = d.position(caret)
        ui.sigToken += 1
        let token = ui.sigToken
        c.signatureHelp(url: d.url, line: p["line"] ?? 0, col: p["character"] ?? 0) { [weak self, weak d] sig in
            guard let self, let d, token == self.ui.sigToken, d === self.current else { return }
            guard let sig else { self.closeSignature(); return }
            self.presentSignature(sig, at: caret, d)
        }
    }

    private func presentSignature(_ sig: LSPSignature, at i: Int, _ d: Doc) {
        let p = Style.pal(d.textView.effectiveAppearance)
        let s = NSMutableAttributedString(string: sig.label, attributes: [.font: Style.mono, .foregroundColor: p.muted])
        if let r = sig.active, NSMaxRange(r) <= s.length {
            s.addAttributes([.font: NSFontManager.shared.convert(Style.mono, toHaveTrait: .boldFontMask), .foregroundColor: p.text], range: r)
        }
        let pop = ui.sig ?? HoverPopover(frame: .zero)
        pop.set(attributed: s)
        ui.sig = pop
        ui.sigText = sig.label
        let r = view.convert(d.caretRect(i), from: d.textView)
        var y = r.maxY + 2 // above the line: completion opens below it
        if y + pop.frame.height > view.bounds.height - 4 { y = max(r.minY - pop.frame.height - 2, 4) }
        pop.frame.origin = NSPoint(x: min(max(r.minX, 4), max(view.bounds.width - pop.frame.width - 4, 4)), y: y)
        if pop.superview == nil { view.addSubview(pop, positioned: .above, relativeTo: nil) }
    }

    func closeSignature() {
        ui.sigToken += 1
        ui.sig?.removeFromSuperview()
        ui.sig = nil
        ui.sigText = nil
    }

    // MARK: references

    /// The trimmed text of each location's line: open tabs from memory, other files read off main.
    func lineTexts(_ locs: [LSPLocation], done: @escaping ([String]) -> Void) {
        var out = [String](repeating: "", count: locs.count)
        var rest: [(Int, LSPLocation)] = []
        for (i, l) in locs.enumerated() {
            if let d = docs.first(where: { sameFile($0.url, l.url) }) {
                let s = d.starts, line = min(l.range.start.line, s.count - 1)
                let end = line + 1 < s.count ? s[line + 1] : d.ns.length
                out[i] = d.ns.substring(with: NSRange(location: s[line], length: end - s[line]))
            } else { rest.append((i, l)) }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var files: [URL: [String]] = [:]
            for (i, l) in rest {
                if files[l.url] == nil {
                    let data = (try? Data(contentsOf: l.url, options: .mappedIfSafe)).flatMap { $0.count <= 8 << 20 ? $0 : nil } ?? Data()
                    files[l.url] = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
                }
                let lines = files[l.url]!
                if l.range.start.line < lines.count { out[i] = lines[l.range.start.line] }
            }
            let trimmed = out.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) }
            DispatchQueue.main.async { done(trimmed) }
        }
    }
}

// MARK: commands (palettes live in the app delegate)

extension AppDelegate {
    private func relPath(_ u: URL) -> String {
        guard let root = search.root?.path, u.path.hasPrefix(root + "/") else { return tildePath(u.path) }
        return String(u.path.dropFirst(root.count + 1))
    }

    @objc func goToSymbol(_ sender: Any?) {
        guard let d = editor.current else { return }
        let show = { [weak self] (syms: [LSPSymbol], empty: String) in
            guard let self else { return }
            let rows = syms.enumerated().map { i, s in
                ListRow(title: String(repeating: "  ", count: min(s.depth, 4)) + s.name, hint: d.lang == .md ? "" : LSPDecode.symbolKind(s.kind), tag: i)
            }
            self.palettes.show(in: self.rootView, placeholder: syms.isEmpty ? empty : "Go to symbol in \(d.url.lastPathComponent)…", items: rows) { [weak self] i in
                guard let self, i < self.palettes.panel.shown.count else { return }
                self.editor.reveal(d, syms[self.palettes.panel.shown[i].tag].range)
            }
        }
        if d.lang == .md { show(markdownHeadings(d.ns), "No headings in this file"); return }
        guard let (_, c, _, _) = editor.lspTarget(), c.supports("documentSymbolProvider") else {
            if case .restricted? = LSPHub.shared.status(for: d) { show([], "Trust this folder to list symbols: language servers are off") }
            else { show([], "Symbols need a language server for this file") }
            return
        }
        c.symbols(url: d.url) { syms in show(syms, "No symbols in this file") }
    }

    @objc func findReferences(_ sender: Any?) {
        guard let (d, c, line, col) = editor.lspTarget() else { NSSound.beep(); return }
        let ver = d.version
        c.references(url: d.url, line: line, col: col) { [weak self] locs in
            guard let self, d.version == ver else { return }
            if locs.count == 1 { self.editor.jump(to: locs[0]); return }
            let sorted = locs.sorted { ($0.url.path, $0.range.start.line, $0.range.start.col) < ($1.url.path, $1.range.start.line, $1.range.start.col) }
            self.editor.lineTexts(sorted) { [weak self] texts in
                guard let self else { return }
                let rows = sorted.enumerated().map { i, l in ListRow(title: texts[i].isEmpty ? "(empty line)" : texts[i], hint: "\(self.relPath(l.url)):\(l.range.start.line + 1)", tag: i) }
                self.palettes.show(in: self.rootView, placeholder: sorted.isEmpty ? "No references found" : "\(sorted.count) references", items: rows) { [weak self] i in
                    guard let self, i < self.palettes.panel.shown.count else { return }
                    self.editor.jump(to: sorted[self.palettes.panel.shown[i].tag])
                }
            }
        }
    }

    @objc func renameSymbol(_ sender: Any?) {
        guard let (d, c, line, col) = editor.lspTarget(), c.supports("renameProvider") else { NSSound.beep(); return }
        let caret = d.textView.selectedRange().location
        var end = caret
        while d.isWordChar(at: end) { end += 1 }
        let start = d.wordStart(caret)
        guard end > start else { NSSound.beep(); return }
        let word = d.ns.substring(with: NSRange(location: start, length: end - start)), ver = d.version
        palettes.show(in: rootView, placeholder: "New name for \(word)", items: [], filter: { q, _ in
            let n = q.trimmingCharacters(in: .whitespaces)
            return [ListRow(title: n.isEmpty || n == word ? "Type a new name for \(word)" : "Rename \(word) to \(n)")]
        }) { [weak self] _ in
            guard let self else { return }
            let n = self.palettes.panel.query.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty, n != word, d.version == ver else { return }
            c.rename(url: d.url, line: line, col: col, to: n) { [weak self] edit, error in self?.editor.applyRename(edit, error: error) }
        }
        palettes.panel.reset(query: word, selectAll: true)
    }

    @objc func showProblems(_ sender: Any?) {
        let all = editor.allProblems()
        let pal = Style.pal(window.effectiveAppearance)
        let rows = all.enumerated().map { i, p in
            ListRow(title: p.diag.message.components(separatedBy: "\n")[0], hint: "\(relPath(p.url)):\(p.diag.range.start.line + 1)", dot: pal.severity(p.diag.severity), tag: i)
        }
        let errors = all.filter { $0.diag.severity == 1 }.count, warnings = all.filter { $0.diag.severity == 2 }.count
        palettes.show(in: rootView, placeholder: all.isEmpty ? "No problems" : "\(errors) errors, \(warnings) warnings, \(all.count - errors - warnings) other", items: rows) { [weak self] i in
            guard let self, i < self.palettes.panel.shown.count else { return }
            let p = all[self.palettes.panel.shown[i].tag]
            self.editor.jump(to: LSPLocation(url: p.url, range: p.diag.range))
        }
    }

    /// Cmd-.: quick fixes for the problems under the selection, then refactors; preferred fixes first.
    @objc func quickFix(_ sender: Any?) {
        guard let (d, c, _, _) = editor.lspTarget(), c.supports("codeActionProvider") else { NSSound.beep(); return }
        let sel = d.textView.selectedRange(), a = d.position(sel.location), b = d.position(NSMaxRange(sel))
        let range = LSPRange(start: LSPPosition(line: a["line"]!, col: a["character"]!), end: LSPPosition(line: b["line"]!, col: b["character"]!))
        let diags = editor.problemsFor(d).filter { $0.range.start.line <= range.end.line && $0.range.end.line >= range.start.line }.map(\.raw)
        let ver = d.version
        c.codeActions(url: d.url, range: range, diagnostics: diags) { [weak self] actions in
            guard let self, d.version == ver else { return }
            let list = actions.filter { !$0.disabled }.enumerated().sorted {
                ($0.element.preferred ? 0 : 1, $0.element.kind.hasPrefix("quickfix") ? 0 : 1, $0.offset) < ($1.element.preferred ? 0 : 1, $1.element.kind.hasPrefix("quickfix") ? 0 : 1, $1.offset)
            }.map(\.element)
            let rows = list.enumerated().map { i, x in ListRow(title: x.title, hint: x.kind, tag: i) }
            self.palettes.show(in: self.rootView, placeholder: list.isEmpty ? "No quick fixes here" : "Quick fix…", items: rows) { [weak self] i in
                guard let self, i < self.palettes.panel.shown.count else { return }
                self.editor.run(list[self.palettes.panel.shown[i].tag], on: c)
            }
        }
    }

    /// Cmd-T: symbols across the project, asked from the server as you type.
    @objc func goToProjectSymbol(_ sender: Any?) {
        guard let c = LSPHub.shared.anyReady(prefer: editor.current?.lsp) else {
            palettes.show(in: rootView, placeholder: "Project symbols need a running language server (trust the folder, open a code file)", items: []) { _ in }
            return
        }
        var found: [LSPWorkspaceSymbol] = []
        palettes.show(in: rootView, placeholder: "Go to symbol in project…", items: [], filter: { _, items in items }, onQuery: { [weak self] q in
            guard !q.isEmpty else { found = []; self?.palettes.panel.items = []; return }
            c.workspaceSymbols(q) { syms in
                guard let self, self.palettes.isOpen, self.palettes.panel.query == q else { return }
                found = syms
                self.palettes.panel.items = syms.enumerated().map { i, s in
                    ListRow(title: s.name, hint: "\(LSPDecode.symbolKind(s.kind)) · \(self.relPath(s.location.url)):\(s.location.range.start.line + 1)", tag: i)
                }
            }
        }) { [weak self] i in
            guard let self, i < self.palettes.panel.shown.count else { return }
            let t = self.palettes.panel.shown[i].tag
            if t < found.count { self.editor.jump(to: found[t].location) }
        }
    }

    @objc func nextProblem(_ sender: Any?) { editor.nextProblem(forward: true) }
    @objc func previousProblem(_ sender: Any?) { editor.nextProblem(forward: false) }
    @objc func formatDocument(_ sender: Any?) { editor.formatCurrent() }
}

/// Markdown "#" headings as symbols, so Go to Symbol works without a server.
func markdownHeadings(_ s: NSString) -> [LSPSymbol] {
    var out: [LSPSymbol] = []
    var line = 0, fenced = false
    s.enumerateLines { l, _ in
        let t = l.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("```") || t.hasPrefix("~~~") { fenced.toggle() }
        let level = l.prefix { $0 == "#" }.count
        if !fenced, (1...6).contains(level), l.dropFirst(level).first == " " {
            let name = l.dropFirst(level).trimmingCharacters(in: .whitespaces)
            out.append(LSPSymbol(name: name, kind: 0, range: LSPRange(start: LSPPosition(line: line, col: 0), end: LSPPosition(line: line, col: (l as NSString).length)), depth: level - 1))
        }
        line += 1
    }
    return out
}

// MARK: self test

func lspFeaturesSelfTest() {
    func pos(_ l: Int, _ c: Int) -> [String: Int] { ["line": l, "character": c] }
    func rng(_ l0: Int, _ c0: Int, _ l1: Int, _ c1: Int) -> [String: Any] { ["start": pos(l0, c0), "end": pos(l1, c1)] }
    let r = LSPRange(start: LSPPosition(line: 0, col: 0), end: LSPPosition(line: 0, col: 1))

    // workspace edits: changes, documentChanges, file operations counted
    let ch = LSPDecode.workspaceEdit(["changes": ["file:///b.go": [["range": rng(0, 0, 0, 1), "newText": "x"]], "file:///a.go": []]])!
    precondition(ch.changes.map(\.url.path) == ["/a.go", "/b.go"] && ch.changes[1].edits == [LSPTextEdit(range: r, newText: "x")] && ch.fileOps == 0, "changes form")
    let dc = LSPDecode.workspaceEdit(["documentChanges": [["textDocument": ["uri": "file:///a.go", "version": 3], "edits": [["range": rng(0, 0, 0, 1), "newText": "y"]]],
                                                          ["kind": "rename", "oldUri": "file:///a.go", "newUri": "file:///c.go"]]])!
    precondition(dc.changes.count == 1 && dc.changes[0].edits[0].newText == "y" && dc.fileOps == 1, "documentChanges form, rename op counted")
    precondition(LSPDecode.workspaceEdit(nil) == nil, "null edit")

    // symbols: tree flattened in file order with depth; flat SymbolInformation
    let tree: [[String: Any]] = [["name": "T", "kind": 23, "range": rng(0, 0, 9, 1), "selectionRange": rng(0, 5, 0, 6),
                                  "children": [["name": "m", "kind": 6, "range": rng(2, 0, 3, 1), "selectionRange": rng(2, 7, 2, 8)]]],
                                 ["name": "f", "kind": 12, "range": rng(11, 0, 12, 1), "selectionRange": rng(11, 5, 11, 6)]]
    precondition(LSPDecode.symbols(tree).map { "\($0.name)\($0.depth)" } == ["T0", "m1", "f0"] && LSPDecode.symbols(tree)[0].range.start.col == 5, "symbol tree")
    let flat: [[String: Any]] = [["name": "b", "kind": 12, "location": ["uri": "file:///a", "range": rng(4, 0, 4, 1)]],
                                 ["name": "a", "kind": 6, "containerName": "T", "location": ["uri": "file:///a", "range": rng(1, 0, 1, 1)]]]
    precondition(LSPDecode.symbols(flat).map { "\($0.name)\($0.depth)" } == ["a1", "b0"], "flat symbols sorted by line")
    let f12 = NSMenuItem(title: "", action: nil, keyEquivalent: String(UnicodeScalar(NSF12FunctionKey)!)), up = NSMenuItem(title: "", action: nil, keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!))
    f12.keyEquivalentModifierMask = .shift; up.keyEquivalentModifierMask = .option
    precondition(f12.keyHint == "⇧F12" && up.keyHint == "⌥↑", "key hints: \(f12.keyHint) \(up.keyHint)")
    precondition(LSPDecode.symbolKind(12) == "function" && LSPDecode.symbolKind(23) == "struct" && LSPDecode.symbolKind(99) == "", "kind names")

    // signature help: parameter by string or by offsets
    let sig: [String: Any] = ["signatures": [["label": "f(a int, b string)", "parameters": [["label": "a int"], ["label": [9, 17]]]]], "activeParameter": 1]
    precondition(LSPDecode.signature(sig) == LSPSignature(label: "f(a int, b string)", active: NSRange(location: 9, length: 8)), "offset label")
    var s1 = sig; s1["activeParameter"] = 0
    precondition(LSPDecode.signature(s1)?.active == NSRange(location: 2, length: 5), "string label")
    precondition(LSPDecode.signature(["signatures": []]) == nil && LSPDecode.signature(nil) == nil, "no signature")

    // markdown headings, not inside code fences
    let md = "# A\ntext\n## B\n```\n# not\n```\n### C\n#nospace\n" as NSString
    precondition(markdownHeadings(md).map { "\($0.name)\($0.depth)@\($0.range.start.line)" } == ["A0@0", "B1@2", "C2@6"], "headings: \(markdownHeadings(md).map(\.name))")

    // edits from a server: one undo step, same-position inserts keep their order, the caret follows
    let wasActive = Bench.active
    Bench.active = true
    defer { Bench.active = wasActive }
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-lspfeat-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let u = dir.appendingPathComponent("a.go")
    try? "package a\nfunc  f( ) {}\nvar x = f\n".write(to: u, atomically: true, encoding: .utf8)
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    area.open(u)
    let d = area.current!
    func lr(_ l0: Int, _ c0: Int, _ l1: Int, _ c1: Int) -> LSPRange { LSPRange(start: LSPPosition(line: l0, col: c0), end: LSPPosition(line: l1, col: c1)) }
    d.textView.setSelectedRange(NSRange(location: 32, length: 0)) // on "f" in "var x = f"
    area.applyLSPEdits(d, [LSPTextEdit(range: lr(1, 4, 1, 6), newText: " "), LSPTextEdit(range: lr(1, 7, 1, 10), newText: "()"),
                           LSPTextEdit(range: lr(2, 0, 2, 0), newText: "// 1\n"), LSPTextEdit(range: lr(2, 0, 2, 0), newText: "// 2\n")])
    precondition(d.ns as String == "package a\nfunc f() {}\n// 1\n// 2\nvar x = f\n", "server edits applied: \(d.ns)")
    precondition(d.ns.character(at: d.textView.selectedRange().location) == 102 && d.textView.selectedRange().location == 40, "caret followed: \(d.textView.selectedRange())")
    RunLoop.main.run(until: Date() + 0.02)
    d.undo.undo()
    precondition(d.ns as String == "package a\nfunc  f( ) {}\nvar x = f\n", "one undo step")

    // problems: errors first, F8 steps through this file and wraps; no server means save is a plain save
    let other = URL(fileURLWithPath: "/zzz/z.go") // sorts after the temp folder
    area.problems = [other: [LSPDiagnostic(range: lr(0, 0, 0, 1), severity: 1, message: "z err", source: nil)],
                     d.url: [LSPDiagnostic(range: lr(2, 4, 2, 5), severity: 2, message: "warn x", source: nil),
                             LSPDiagnostic(range: lr(1, 5, 1, 6), severity: 1, message: "err f", source: nil)]]
    precondition(area.allProblems().map(\.diag.message) == ["err f", "z err", "warn x"], "problem order: \(area.allProblems().map(\.diag.message))")
    d.textView.setSelectedRange(NSRange(location: 0, length: 0))
    area.nextProblem(forward: true)
    precondition(d.textView.selectedRange() == NSRange(location: 15, length: 1) && area.ui.hoverText == "err f", "F8: first problem after the caret, message shown")
    area.nextProblem(forward: true)
    precondition(d.textView.selectedRange().location == 28 && area.ui.hoverText == "warn x", "F8 again: the next one")
    area.nextProblem(forward: true)
    precondition(d.textView.selectedRange().location == 15, "F8 wraps")
    area.nextProblem(forward: false)
    precondition(d.textView.selectedRange().location == 28, "Shift-F8 wraps back")
    area.closeHover()
    let wasFormat = UserDefaults.standard.object(forKey: "formatOnSave")
    Prefs.formatOnSave = true
    defer { if let wasFormat { UserDefaults.standard.set(wasFormat, forKey: "formatOnSave") } else { UserDefaults.standard.removeObject(forKey: "formatOnSave") } }
    d.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
    area.saveCurrent()
    precondition(!d.dirty && (try? String(contentsOf: u, encoding: .utf8))?.hasPrefix("xpackage") == true, "format on save without a server saves right away")

    // code actions: a bare Command, a CodeAction with an edit, a disabled one
    let acts = LSPDecode.codeActions([
        ["title": "Organize", "command": "x.organize", "arguments": [1]],
        ["title": "Fix it", "kind": "quickfix", "isPreferred": true, "edit": ["changes": [u.absoluteString: [["range": ["start": ["line": 0, "character": 0], "end": ["line": 0, "character": 1]], "newText": ""]]]]],
        ["title": "Nope", "kind": "refactor", "disabled": ["reason": "no"]],
    ])
    precondition(acts.count == 3 && acts[0].command?["command"] as? String == "x.organize" && acts[0].edit == nil, "a bare Command runs as is")
    precondition(acts[1].preferred && acts[1].kind == "quickfix" && acts[1].edit?.changes.first?.edits.count == 1 && acts[2].disabled, "action fields")
    let beforeFix = d.ns as String
    area.run(acts[1], on: LSPClient(exe: "/usr/bin/true", args: [], root: dir, path: [])) // never started: an edit-only action needs no server
    precondition(d.ns as String == String(beforeFix.dropFirst()), "quick fix edit applied: \(d.ns)")
    // workspace symbols: SymbolInformation, and WorkspaceSymbol whose location has no range
    let ws = LSPDecode.workspaceSymbols([
        ["name": "Foo", "kind": 12, "containerName": "pkg", "location": ["uri": u.absoluteString, "range": ["start": ["line": 3, "character": 5], "end": ["line": 3, "character": 8]]]],
        ["name": "Bar", "kind": 5, "location": ["uri": u.absoluteString]],
        ["name": "bad"],
    ])
    precondition(ws.count == 2 && ws[0].location.range.start.line == 3 && ws[0].container == "pkg" && ws[1].location.range.start.line == 0, "workspace symbols")
}
