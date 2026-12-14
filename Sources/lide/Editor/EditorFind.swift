import AppKit

extension EditorArea {
    // MARK: find

    func finder(_ tag: Int) {
        switch tag {
        case 2: findNext()
        case 3: findPrevious()
        case 7: // use selection for find
            if let d = current { let s = d.textView.selectedRange(); if s.length > 0 { findBar.set(query: d.ns.substring(with: s)); if !findBar.isHidden { runFind() } } }
        case 12: showFind(replace: true)
        default: showFind()
        }
    }

    /// Replace needs a doc we may edit as a whole: loaded, not over 8 MB, not read-only.
    var canReplace: Bool {
        guard let d = current else { return false }
        return d.loaded && !d.large && d.readOnlyReason == nil && d.textView.isEditable
    }

    func showFind(replace: Bool = false) {
        guard let d = current else { return }
        if replace { findBar.showsReplace = true } else if findBar.isHidden { findBar.showsReplace = false } // plain Cmd-F after a replace session: find only
        findBar.replaceEnabled = canReplace
        findHeight.constant = Style.findH * (findBar.showsReplace ? 2 : 1)
        if findBar.isHidden { findBar.isHidden = false }
        let sel = d.textView.selectedRange()
        if sel.length > 0, sel.length < 200 {
            let s = d.ns.substring(with: sel)
            if !s.contains("\n") { findBar.set(query: s) }
        }
        findBar.focus()
        runFind()
    }

    func closeFind() {
        guard !findBar.isHidden else { return }
        ui.findToken += 1
        if let d = current { clearMatchMarks(d) }
        ui.matches = []
        findBar.isHidden = true
        findHeight.constant = 0
        if let d = current { d.textView.window?.makeFirstResponder(d.textView) }
    }

    private func clearMatchMarks(_ d: Doc) {
        let r = NSIntersectionRange(ui.findPainted, NSRange(location: 0, length: d.ns.length))
        if r.length > 0 { d.textView.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: r) }
        ui.findPainted = NSRange(location: 0, length: 0)
    }

    func runFind() {
        guard let d = current else { return }
        ui.findToken += 1
        let token = ui.findToken, opts = findBar.options
        clearMatchMarks(d)
        ui.matches = []
        guard FindEngine.regex(opts) != nil, !d.large else { updateFindCount(); return } // large files: no list, next/previous search a window
        let snap = d.ns.copy() as! NSString, mark = d.edits
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak d] in
            let found = FindEngine.matches(snap, opts) ?? []
            DispatchQueue.main.async {
                guard let self, let d, token == self.ui.findToken, d.edits == mark else { return }
                self.ui.matches = found
                self.paintMatches(d)
                self.updateFindCount()
            }
        }
    }

    /// Match highlights (search match color, temporary attributes) for the lines in view and a margin.
    func paintMatches(_ d: Doc) {
        guard !findBar.isHidden, let lm = d.textView.layoutManager else { return }
        clearMatchMarks(d)
        let len = d.ns.length, v = d.visibleChars
        let win = NSIntersectionRange(NSRange(location: max(0, v.location - 5000), length: v.length + 10_000), NSRange(location: 0, length: len))
        var lo = 0, hi = ui.matches.count // first match that ends at or after win start
        while lo < hi { let m = (lo + hi) / 2; if NSMaxRange(ui.matches[m]) < win.location { lo = m + 1 } else { hi = m } }
        let color = Style.pal(d.textView.effectiveAppearance).searchMatch
        var i = lo
        while i < ui.matches.count, ui.matches[i].location < NSMaxRange(win) {
            lm.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: ui.matches[i])
            i += 1
        }
        ui.findPainted = win
    }

    private func updateFindCount() {
        guard let d = current else { return }
        let sel = d.textView.selectedRange()
        let idx = ui.matches.firstIndex { $0.location >= sel.location } ?? max(ui.matches.count - 1, 0)
        findBar.setCount(current: min(idx + 1, ui.matches.count), total: ui.matches.count)
    }

    /// Text a match turns into: the replacement as typed, or with $1 style groups in regex mode.
    private func replacementText(_ re: NSRegularExpression, _ m: NSTextCheckingResult, _ s: String) -> String {
        let t = findBar.replacement
        return re.replacementString(for: m, in: s, offset: 0, template: findBar.options.regex ? t : NSRegularExpression.escapedTemplate(for: t))
    }

    /// If the selection is a match, replace it; then select the next match (wrapping). Goes through insertText: one normal edit.
    func replaceCurrent() {
        guard canReplace, let d = current, let re = FindEngine.regex(findBar.options) else { return }
        let sel = d.textView.selectedRange(), s = d.ns as String
        var from = sel.location, replaced = false
        let emptyPicked = sel.length == 0 && ui.emptyHit.map { $0.range == sel && $0.edits == d.edits } == true
        ui.emptyHit = nil
        if sel.length > 0 || emptyPicked, let m = re.firstMatch(in: s, options: [.anchored, .withTransparentBounds, .withoutAnchoringBounds], range: sel), m.range == sel {
            let rep = replacementText(re, m, s)
            d.textView.insertText(rep, replacementRange: sel)
            from = sel.location + (rep as NSString).length
            replaced = true
        }
        let ns = d.ns, str = ns as String
        func first(_ r: NSRange) -> NSRange? {
            var hit: NSRange?
            re.enumerateMatches(in: str, options: [.withTransparentBounds, .withoutAnchoringBounds], range: r) { m, _, stop in
                guard let m else { return }
                if replaced && m.range.length == 0 && m.range.location == from { return } // $ or \b right after what we inserted: move on
                hit = m.range; stop.pointee = true
            }
            return hit
        }
        from = min(from, ns.length)
        guard let t = first(NSRange(location: from, length: ns.length - from)) ?? first(NSRange(location: 0, length: ns.length)) else { findBar.setCount(current: 0, total: 0); return }
        if t.length == 0 { ui.emptyHit = (t, d.edits) }
        d.textView.setSelectedRange(t)
        d.textView.scrollRangeToVisible(t)
        d.textView.showFindIndicator(for: t)
    }

    /// Every match at once, as ONE edit from the first match to the last: one undo step, one change for LSP and tree-sitter.
    /// The new text is built off main on a snapshot (a regex can be slow); it is applied only if the doc did not change meanwhile.
    func replaceAll(done: ((Int) -> Void)? = nil) {
        guard canReplace, !ui.replacing, let d = current, let re = FindEngine.regex(findBar.options) else { done?(0); return }
        ui.replacing = true
        let snap = d.ns.copy() as! NSString, mark = d.edits
        let t = findBar.replacement, template = findBar.options.regex ? t : NSRegularExpression.escapedTemplate(for: t)
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak d] in
            let s = snap as String
            var out = "", n = 0, start = 0, end = 0
            re.enumerateMatches(in: s, options: [], range: NSRange(location: 0, length: snap.length)) { m, _, _ in
                guard let m else { return } // zero-length matches count too (^ -> "> "), as in stringByReplacingMatches
                if n == 0 { start = m.range.location; end = start }
                out += snap.substring(with: NSRange(location: end, length: m.range.location - end)) + re.replacementString(for: m, in: s, offset: 0, template: template)
                end = NSMaxRange(m.range)
                n += 1
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.ui.replacing = false
                guard let d else { done?(0); return }
                guard d.edits == mark else { alert("\(d.url.lastPathComponent) changed while Replace All was running. Nothing was replaced; run it again."); done?(0); return }
                if n > 0 {
                    d.textView.insertText(out, replacementRange: NSRange(location: start, length: end - start))
                    d.textView.setSelectedRange(NSRange(location: start, length: 0))
                    d.textView.scrollRangeToVisible(NSRange(location: start, length: 0))
                }
                done?(n)
            }
        }
    }

    func findNext() { step(forward: true) }
    func findPrevious() { step(forward: false) }

    private func step(forward: Bool) {
        guard let d = current else { return }
        if findBar.isHidden { showFind(); return }
        let sel = d.textView.selectedRange()
        var target: NSRange?
        if !ui.matches.isEmpty {
            target = forward ? (ui.matches.first { $0.location >= NSMaxRange(sel) } ?? ui.matches.first)
                             : (ui.matches.last { NSMaxRange($0) <= sel.location } ?? ui.matches.last)
        } else if let re = FindEngine.regex(findBar.options) { // no list yet (still searching) or a large file: look in a window around the caret
            // on a background copy of the window; the selection moves when it answers
            let len = d.ns.length, span = 8 << 20, margin = 256
            let from = min(NSMaxRange(sel), len)
            let range = forward ? NSRange(location: from, length: min(span, len - from))
                                : NSRange(location: max(0, sel.location - span), length: min(span, sel.location))
            // copy a little context on each side so ^, $, \b and lookarounds see the real neighbors, not the cut
            let lo = max(0, range.location - margin), outer = NSRange(location: lo, length: min(len, NSMaxRange(range) + margin) - lo)
            let snap = d.ns.substring(with: outer) as NSString, mark = d.edits
            let inner = NSRange(location: range.location - lo, length: range.length)
            ui.stepToken += 1
            let token = ui.stepToken
            DispatchQueue.global(qos: .userInitiated).async { [weak self, weak d] in
                let ms = re.matches(in: snap as String, options: [.withTransparentBounds, .withoutAnchoringBounds], range: inner).map(\.range).filter { $0.length > 0 }
                let hit = (forward ? ms.first : ms.last).map { NSRange(location: $0.location + lo, length: $0.length) }
                DispatchQueue.main.async {
                    guard let self, let d, token == self.ui.stepToken, d.edits == mark, d === self.current else { return }
                    if let t = hit { self.jumpToMatch(d, t) } else { self.findBar.setCount(current: 0, total: 0) } // nothing in the 8 MB around the caret

                }
            }
            return
        }
        guard let t = target else { return }
        jumpToMatch(d, t)
    }

    private func jumpToMatch(_ d: Doc, _ t: NSRange) {
        d.textView.setSelectedRange(t)
        d.textView.scrollRangeToVisible(t)
        d.textView.showFindIndicator(for: t)
        updateFindCount()
        paintMatches(d)
    }
}
