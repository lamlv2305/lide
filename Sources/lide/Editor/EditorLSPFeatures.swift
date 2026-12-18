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
        guard let d = focused else { return }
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
        pushNav()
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
