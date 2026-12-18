import AppKit

// MARK: commands (palettes live in the app delegate)

extension AppDelegate {
    private func relPath(_ u: URL) -> String {
        let r = search.folders.rel(u.path)
        return r == u.path ? tildePath(u.path) : r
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
            func rank(_ a: LSPCodeAction) -> Int { a.preferred ? 0 : a.kind.hasPrefix("quickfix") ? 1 : a.kind.hasPrefix("refactor") ? 2 : 3 } // gopls' Fill struct above its Browse… actions
            let list = actions.filter { !$0.disabled }.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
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
