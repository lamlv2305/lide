import AppKit

extension EditorArea {
    func wireUI() {
        let hub = LSPHub.shared
        hub.onDiagnostics = { [weak self] url, list in self?.diagnostics(url, list) }
        hub.onStatus = { [weak self] _, _ in self?.emitStatus() }
        hub.onApplyEdit = { [weak self] e in self?.applyWorkspaceEdit(e) ?? false }
        NotificationCenter.default.addObserver(forName: LSPHub.trustDidChange, object: hub, queue: .main) { [weak self] _ in self?.emitStatus() }
        let m = NSMenu()
        m.delegate = self
        tabBar.menu = m
        findBar.onChange = { [weak self] _ in self?.runFind() }
        findBar.onNext = { [weak self] in self?.findNext() }
        findBar.onPrev = { [weak self] in self?.findPrevious() }
        findBar.onClose = { [weak self] in self?.closeFind() }
        findBar.onReplace = { [weak self] in self?.replaceCurrent() }
        findBar.onReplaceAll = { [weak self] in self?.replaceAll() }
    }

    func wire(_ d: Doc) {
        guard let tv = d.textView as? EditorTextView else { return }
        tv.onFinder = { [weak self] tag in self?.finder(tag) }
        tv.onKey = { [weak self, weak d] e in
            guard let self, let d else { return false }
            return self.handleKey(e, d)
        }
        tv.onCmdClick = { [weak self] i in self?.goToDefinition(at: i); return true }
        tv.onHover = { [weak self] i in self?.hoverMoved(i) }
        d.gutterMenu = { [weak self, weak d] line in d.flatMap { self?.hunkMenu($0, line: line) } }
        d.gutter?.onFold = { [weak self, weak d] line in if let self, let d { self.toggleFold(d, line: line) } }
    }

    // MARK: git changes

    /// The changed block at a line: a block of new or changed lines that holds it, or lines deleted just above it.
    func hunk(_ d: Doc, line: Int) -> (base: Range<Int>, cur: Range<Int>)? {
        guard let base = d.base else { return nil }
        let cur = hashLines(d.textView.string)
        return lineHunks(base, cur).first { $0.cur.isEmpty ? min($0.cur.lowerBound, cur.count - 1) == line : $0.cur.contains(line) }
    }

    /// Put git's lines back for the block at line. One undo step.
    @discardableResult
    func revertHunk(_ d: Doc, line: Int) -> Bool {
        guard let h = hunk(d, line: line), let old = d.baseLines else { return false }
        let s = d.starts, eol = d.crlf ? "\r\n" : "\n", n = d.ns.length
        let start = h.cur.lowerBound < s.count ? s[h.cur.lowerBound] : n
        let end = h.cur.upperBound < s.count ? s[h.cur.upperBound] : n
        let lines = old[h.base]
        var text: String
        if h.cur.isEmpty, h.cur.lowerBound >= s.count { // deleted after the last line, which has no break
            text = eol + lines.joined(separator: eol)
        } else {
            text = lines.map { $0 + eol }.joined()
            if h.cur.upperBound >= s.count, h.base.upperBound >= old.count, !text.isEmpty { text.removeLast() } // the file's last line has no break ("\r\n" is one Character)
        }
        guard applyEdits(d.textView, [(NSRange(location: start, length: end - start), text)]) else { return false }
        d.textView.setSelectedRange(NSRange(location: start, length: 0))
        return true
    }

    func revertAtCaret() {
        guard let d = current else { return }
        if !revertHunk(d, line: Doc.lineIndex(d.starts, d.textView.selectedRange().location)) { NSSound.beep() }
    }

    func hunkMenu(_ d: Doc, line: Int) -> NSMenu? {
        guard let h = hunk(d, line: line), let old = d.baseLines else { return nil }
        let m = NSMenu()
        let shown = old[h.base].prefix(12)
        if shown.isEmpty {
            m.addItem(withTitle: "Added lines: git has nothing here", action: nil, keyEquivalent: "").isEnabled = false
        } else {
            m.addItem(withTitle: h.cur.isEmpty ? "Deleted here:" : "Before:", action: nil, keyEquivalent: "").isEnabled = false
            for l in shown {
                let i = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                i.attributedTitle = NSAttributedString(string: l.isEmpty ? " " : String(l.prefix(120)), attributes: [.font: Style.mono])
                i.isEnabled = false
                m.addItem(i)
            }
            if h.base.count > shown.count { m.addItem(withTitle: "… \(h.base.count - shown.count) more lines", action: nil, keyEquivalent: "").isEnabled = false }
        }
        m.addItem(.separator())
        m.addItem(ActionItem("Revert Change") { [weak self, weak d] in if let self, let d { self.revertHunk(d, line: line) } })
        return m
    }

    // contract for the command palette
    func closeTab() { closeCurrent() }
    func nextTab() { cycle(1) }
    func prevTab() { cycle(-1) }

    func openFile(_ url: URL, select: NSRange?) {
        if let d = docs.first(where: { sameFile($0.url, url) }) { show(d) } else { open(url) }
        guard let d = docs.first(where: { sameFile($0.url, url) }), let r = select else { return }
        whenLoaded(d) { [weak d] in
            guard let d else { return }
            let r = NSIntersectionRange(r, NSRange(location: 0, length: d.ns.length))
            d.textView.setSelectedRange(r)
            d.textView.scrollRangeToVisible(r)
        }
    }

    func sameFile(_ a: URL, _ b: URL) -> Bool { a == b || a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }

    /// Every occurrence of query in each file's current text, as rg's --fixed-strings --smart-case found them.
    /// Files open as background tabs, left unsaved; one undo step per file. done: replacements made, files skipped (read-only).
    func replaceInFiles(_ query: String, with r: String, in urls: [URL], done: @escaping (_ count: Int, _ skipped: [String]) -> Void) {
        let opts: NSString.CompareOptions = query.contains(where: \.isUppercase) ? [.literal] : [.literal, .caseInsensitive]
        var count = 0, skipped: [String] = [], left = urls.count
        func finish() { left -= 1; if left == 0 { done(count, skipped) } }
        guard !query.isEmpty, !urls.isEmpty else { done(0, []); return }
        for u in urls {
            guard let d = docs.first(where: { sameFile($0.url, u) }) ?? open(u, show: false) else { skipped.append(u.lastPathComponent); finish(); continue }
            whenLoaded(d) { [weak d] in
                defer { finish() }
                guard let d, d.loaded else { return }
                guard d.readOnlyReason == nil, !d.large else { skipped.append(d.url.lastPathComponent); return }
                let s = d.ns
                var edits: [(NSRange, String)] = [], at = 0
                while at < s.length {
                    let f = s.range(of: query, options: opts, range: NSRange(location: at, length: s.length - at))
                    if f.location == NSNotFound { break }
                    edits.append((f, r))
                    at = NSMaxRange(f)
                }
                if !edits.isEmpty, applyEdits(d.textView, edits) { count += edits.count }
            }
        }
    }

    func whenLoaded(_ d: Doc, _ tries: Int = 300, _ f: @escaping () -> Void) {
        if d.loaded { f() } else if tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.whenLoaded(d, tries - 1, f) } }
    }
}

extension EditorArea {
    func docShown(_ d: Doc) {
        showMap(d)
        emitStatus()
        findBar.replaceEnabled = canReplace
        if !findBar.isHidden { runFind() }
    }

    func selectionChanged(_ d: Doc) {
        (d.textView as? EditorTextView)?.updateBracketMatch()
        revealCaret(d)
        guard d === current else { return }
        emitStatus()
        symbolHighlightSoon(d)
        blameSoon(d)
        if ui.sig != nil { requestSignature(d) } // closes once the caret leaves the call
        if ui.list != nil { refilterCompletion(d) }
    }

    func textChanged(_ d: Doc) {
        closeHover()
        (d.textView as? EditorTextView)?.setSymbolMarks([]) // the boxes would drift; asked again when the caret rests
        if ui.list != nil {
            if ui.incomplete { triggerCompletion() } else { refilterCompletion(d) }
        } else if NSApp?.currentEvent?.type == .keyDown, !d.large, d.lsp != nil {
            let caret = d.textView.selectedRange().location
            if caret > 0, d.ns.character(at: caret - 1) == 46 { triggerCompletion(trigger: ".") }
            else if caret > 1, d.lang == .rust, d.ns.character(at: caret - 1) == 58, d.ns.character(at: caret - 2) == 58 { triggerCompletion(trigger: ":") }
            else if let e = NSApp?.currentEvent, Self.typingCompletes(e.characters, e.modifierFlags, d, caret: caret) { autoComplete(d) }
        }
        if NSApp?.currentEvent?.type == .keyDown, !d.large { signatureAfterEdit(d) }
        if !findBar.isHidden {
            ui.findWork?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.runFind() }
            ui.findWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: w)
        }
    }

    /// A word letter was typed and no list is open: ask now, unless an answer for this word is already on its way
    /// (it is filtered by what was typed when it lands, and dropped if the caret left the word).
    func autoComplete(_ d: Doc) {
        if ui.askedAt == d.wordStart(d.textView.selectedRange().location) { return }
        triggerCompletion()
    }

    /// A key that typed a plain word letter (no Cmd/Ctrl, not mid input method) into a word that is not a number asks for completion.
    static func typingCompletes(_ typed: String?, _ flags: NSEvent.ModifierFlags, _ d: Doc, caret: Int) -> Bool {
        guard let typed, !typed.isEmpty, typed.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }),
              flags.intersection([.command, .control]).isEmpty, !d.textView.hasMarkedText(), d.isWordChar(at: caret - 1) else { return false }
        return !(48...57).contains(d.ns.character(at: d.wordStart(caret)))
    }

    func closePopups() { closeHover(); closeCompletion(); closeSignature() }

    // MARK: diagnostics

    func diagnostics(_ url: URL, _ list: [LSPDiagnostic]) {
        problems[url] = list.isEmpty ? nil : list
        guard let d = docs.first(where: { sameFile($0.url, url) }) else { return }
        applyDiagnostics(d, list)
        if splitPane?.doc === d { paintPane() }
        if d === current { emitStatus() }
    }

    func applyDiagnostics(_ d: Doc, _ list: [LSPDiagnostic]) {
        guard d.loaded, let lm = d.textView.layoutManager else { return }
        let len = d.ns.length
        lm.removeTemporaryAttribute(.lideDiag, forCharacterRange: NSRange(location: 0, length: len))
        for dg in list.sorted(by: { $0.severity > $1.severity }) { // errors last, so they win where ranges overlap
            var r = d.nsRange(dg.range)
            if r.length == 0 { // empty range: the word starting there, else one character
                var e = r.location
                while d.isWordChar(at: e) { e += 1 }
                r = e > r.location ? NSRange(location: r.location, length: e - r.location) : NSRange(location: min(r.location, max(len - 1, 0)), length: min(1, len))
            }
            r = NSIntersectionRange(r, NSRange(location: 0, length: len))
            guard r.length > 0 else { continue }
            lm.addTemporaryAttribute(.lideDiag, value: DiagMark(dg.severity, dg.message), forCharacterRange: r)
        }
        d.diagCounts = (list.filter { $0.severity == 1 }.count, list.filter { $0.severity == 2 }.count)
        d.textView.needsDisplay = true
        d.gutter?.needsDisplay = true
    }
}
