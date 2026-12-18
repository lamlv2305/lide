import AppKit

extension EditorArea {
    // MARK: definition

    func goToDefinition() { goToDefinition(at: nil) }

    func goToDefinition(at index: Int?) {
        guard let d = current, d.loaded, !d.large, d.readOnlyReason == nil, let c = d.lsp else { return }
        let p = d.position(min(index ?? d.textView.selectedRange().location, d.ns.length))
        let ver = d.version
        c.definition(url: d.url, line: p["line"] ?? 0, col: p["character"] ?? 0) { [weak self, weak d] locs in
            guard let self, let d, self.current === d, d.version == ver, let t = locs.first else { return }
            self.jump(to: t)
        }
    }

    func jump(to loc: LSPLocation) {
        pushNav()
        if let d = docs.first(where: { sameFile($0.url, loc.url) }) { show(d) } else { open(loc.url) }
        guard let d = docs.first(where: { sameFile($0.url, loc.url) }) else { return }
        whenLoaded(d) { [weak d] in
            guard let d else { return }
            var r = d.nsRange(loc.range)
            if r.length == 0 { // sourcekit-lsp gives a point at the name's start: select the name
                var e = r.location
                while d.isWordChar(at: e) { e += 1 }
                r.length = e - r.location
            }
            d.textView.setSelectedRange(r)
            d.textView.scrollRangeToVisible(r)
            if r.length > 0 { d.textView.showFindIndicator(for: r) }
            d.textView.window?.makeFirstResponder(d.textView)
        }
    }

    // MARK: hover

    func hoverMoved(_ i: Int?) {
        closeHover()
        guard let i else { return }
        ui.hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in self?.showHover(at: i) }
    }

    func showHover() { showHover(at: current?.textView.selectedRange().location) }

    func showHover(at index: Int?) {
        guard let d = current, let index, d.loaded, !d.large, d.readOnlyReason == nil, index <= d.ns.length else { return }
        ui.hoverToken += 1
        let token = ui.hoverToken, ver = d.version
        let diag = d.diagMark(at: index)?.message
        let p = d.position(index)
        let finish = { [weak self, weak d] (text: String?) in
            guard let self, let d, token == self.ui.hoverToken, self.current === d, d.version == ver else { return }
            let parts = [diag, text].compactMap { $0 }.filter { !$0.isEmpty }
            if !parts.isEmpty { self.presentHover(parts.joined(separator: "\n\n"), at: index, d) }
        }
        if let c = d.lsp { c.hover(url: d.url, line: p["line"] ?? 0, col: p["character"] ?? 0) { finish($0) } } else { finish(nil) }
    }

    func presentHover(_ text: String, at i: Int, _ d: Doc) {
        let pop = HoverPopover(frame: .zero)
        pop.set(text)
        place(pop, below: d.caretRect(i), in: d)
        ui.hover = pop
        ui.hoverText = text
    }

    func closeHover() {
        ui.hoverTimer?.invalidate()
        ui.hoverTimer = nil
        ui.hoverToken += 1
        ui.hover?.removeFromSuperview()
        ui.hover = nil
        ui.hoverText = nil
    }

    /// Under the caret box, or above it when there is no room; always inside the editor area.
    private func place(_ pop: NSView, below caret: NSRect, in d: Doc) {
        let r = view.convert(caret, from: d.textView)
        var y = r.minY - pop.frame.height - 2
        if y < 4 { y = min(r.maxY + 2, max(view.bounds.height - pop.frame.height - 4, 4)) }
        let x = min(max(r.minX, 4), max(view.bounds.width - pop.frame.width - 4, 4))
        pop.frame.origin = NSPoint(x: x, y: y)
        view.addSubview(pop, positioned: .above, relativeTo: nil)
    }

    // MARK: completion

    func triggerCompletion() { triggerCompletion(trigger: nil) }

    func triggerCompletion(trigger: String?) {
        guard let d = current, d.loaded, !d.large, d.readOnlyReason == nil, let c = d.lsp else { return }
        let caret = d.textView.selectedRange().location
        let ws = d.wordStart(caret), p = d.position(caret)
        ui.compToken += 1
        ui.askedAt = ws
        let token = ui.compToken
        c.completion(url: d.url, line: p["line"] ?? 0, col: p["character"] ?? 0, trigger: trigger) { [weak self, weak d] list in
            guard let self, let d, token == self.ui.compToken, self.current === d else { return }
            self.ui.askedAt = nil
            self.ui.items = list.items
            self.ui.incomplete = list.isIncomplete
            self.ui.wordStart = ws
            self.refilterCompletion(d)
        }
    }

    func refilterCompletion(_ d: Doc) {
        let caret = d.textView.selectedRange().location
        guard caret >= ui.wordStart, caret <= d.ns.length, d.textView.selectedRange().length == 0 else { closeCompletion(); return }
        let prefix = d.ns.substring(with: NSRange(location: ui.wordStart, length: caret - ui.wordStart))
        guard (ui.wordStart..<caret).allSatisfy({ d.isWordChar(at: $0) }) else { closeCompletion(); return }
        ui.shown = completionFilter(ui.items, prefix: prefix)
        guard !ui.shown.isEmpty else { closeCompletion(); return }
        let pal = Style.pal(d.textView.effectiveAppearance)
        let rows = ui.shown.map { ListRow(title: $0.label, hint: $0.detail ?? "", dot: pal.color(for: Self.kindCapture($0.kind))) }
        let list: CompletionList
        if let l = ui.list { list = l } else {
            list = CompletionList(frame: .zero)
            list.onPick = { [weak self] i in self?.acceptCompletion(i) }
            ui.list = list
        }
        list.set(rows)
        place(list, below: d.caretRect(ui.wordStart), in: d)
    }

    static func kindCapture(_ k: Int) -> String {
        switch k {
        case 2, 3, 4: "function"
        case 5, 10: "property"
        case 7, 8, 9, 13, 22, 25: "type"
        case 14: "keyword"
        case 15: "string"
        case 20, 21: "constant"
        default: "variable"
        }
    }

    func acceptCompletion(_ i: Int) {
        guard let d = current, i >= 0, i < ui.shown.count else { return }
        let it = ui.shown[i]
        let caret = d.textView.selectedRange().location
        var r = NSRange(location: ui.wordStart, length: max(0, caret - ui.wordStart))
        var text = it.insertText
        if let e = it.edit {
            r = d.nsRange(e.range); text = e.newText
            // the server's range is from when the list was asked; the user typed on since: take the typed letters too (same line only)
            let end = NSMaxRange(r)
            if caret > end, caret <= d.ns.length, !d.ns.substring(with: NSRange(location: end, length: caret - end)).contains("\n") { r.length = caret - r.location }
        }
        closeCompletion()
        r = NSIntersectionRange(r, NSRange(location: 0, length: d.ns.length))
        d.textView.insertText(stripSnippet(text), replacementRange: r)
    }

    func closeCompletion() {
        ui.askedAt = nil
        ui.compToken += 1
        ui.list?.removeFromSuperview()
        ui.list = nil
        ui.items = []
        ui.shown = []
    }

    // MARK: keys

    /// Returns true when the key was ours. Completion takes up/down/Tab/Enter/Esc only while its list is open.
    func handleKey(_ e: NSEvent, _ d: Doc) -> Bool {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let ctrl = flags.contains(.control), opt = flags.contains(.option), cmd = flags.contains(.command)
        switch e.keyCode {
        case 53: // Esc; Opt-Esc asks for completion (Ctrl-Space is often taken by input switching)
            if opt { triggerCompletion(); return true }
            if ui.list != nil { closeCompletion(); return true }
            if ui.hover != nil { closeHover(); return true }
            if ui.sig != nil { closeSignature(); return true }
            if (d.textView as? EditorTextView)?.collapseSelections() == true { return true }
            if !findBar.isHidden { closeFind(); return true }
            return false
        case 49 where ctrl && !cmd: triggerCompletion(); return true
        case 111: goToDefinition(); return true // F12
        case 2 where ctrl && opt: goToDefinition(); return true // Ctrl-Opt-D
        case 126 where ui.list != nil: ui.list?.move(-1); return true
        case 125 where ui.list != nil: ui.list?.move(1); return true
        case 48 where ui.list != nil, 36 where ui.list != nil, 76 where ui.list != nil: ui.list?.pick(); return true
        default: return false
        }
    }
}
