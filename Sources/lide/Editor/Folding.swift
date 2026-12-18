import AppKit

// Code folding by indentation, as VS Code does when no language server gives ranges: a line folds when the next non-blank line is
// indented deeper, down to the last line that is. Folded text stays in the file; its glyphs are made null in the layout manager
// (TextKit 1), so the header line shows "⋯" and the closing line stays. A fold opens when the caret lands in it or an edit touches it.

extension Doc: NSLayoutManagerDelegate {
    /// Index of the line's break (or the end of the text): the end of its visible text.
    func lineEnd(_ l: Int) -> Int {
        let s = starts, ns = self.ns
        var e = l + 1 < s.count ? s[l + 1] : ns.length
        while e > s[l], ns.character(at: e - 1) == 10 || ns.character(at: e - 1) == 13 { e -= 1 }
        return e
    }

    /// Indent in columns; nil for a blank line.
    func indentCols(_ l: Int) -> Int? {
        let s = starts
        return Indent.columns(ns, line: NSRange(location: s[l], length: (l + 1 < s.count ? s[l + 1] : ns.length) - s[l]), tab: Prefs.tabSize)
    }

    /// The text a fold of header line l hides: from the end of l to the end of the last deeper line. nil: l does not fold.
    func foldRegion(_ l: Int) -> NSRange? {
        let n = starts.count
        guard l + 1 < n, let base = indentCols(l) else { return nil }
        var j = l + 1, last = -1
        while j < n {
            if let c = indentCols(j) { if c <= base { break }; last = j }
            j += 1
        }
        guard last > l else { return nil }
        let a = lineEnd(l)
        return NSRange(location: a, length: lineEnd(last) - a)
    }

    /// Cheap check for the gutter: the next non-blank line (within 50) is deeper.
    func foldable(_ l: Int) -> Bool {
        guard let base = indentCols(l) else { return false }
        var j = l + 1
        while j < starts.count && j <= l + 50 { if let c = indentCols(j) { return c > base }; j += 1 }
        return false
    }

    /// The outermost fold that hides the character (its header's own line break included). Binary search.
    func foldHiding(_ i: Int) -> NSRange? {
        let o = outerFolds
        var lo = 0, hi = o.count // first fold starting after i
        while lo < hi { let m = (lo + hi) / 2; if o[m].location <= i { lo = m + 1 } else { hi = m } }
        return lo > 0 && i < NSMaxRange(o[lo - 1]) ? o[lo - 1] : nil
    }

    func isHidden(_ i: Int) -> Bool { !outerFolds.isEmpty && foldHiding(i) != nil }

    /// Index of the first fold starting at or after i.
    func firstFold(from i: Int) -> Int {
        var lo = 0, hi = folds.count
        while lo < hi { let m = (lo + hi) / 2; if folds[m].location < i { lo = m + 1 } else { hi = m } }
        return lo
    }

    /// The fold whose header is line l.
    func fold(onLine l: Int) -> NSRange? {
        guard !folds.isEmpty else { return nil }
        let e = lineEnd(l), k = firstFold(from: e)
        return k < folds.count && folds[k].location == e ? folds[k] : nil
    }

    /// Folds sorted, and the outer ones (no other fold holds them) kept for the binary searches.
    private func store(_ new: [NSRange]) {
        folds = new.sorted { ($0.location, -$0.length) < ($1.location, -$1.length) }
        var out: [NSRange] = []
        for f in folds where out.last.map({ f.location >= NSMaxRange($0) }) ?? true { out.append(f) }
        outerFolds = out
    }

    func setFolds(_ new: [NSRange]) {
        let old = Set(folds.map { NSValue(range: $0) }), now = Set(new.map { NSValue(range: $0) })
        let changed = old.symmetricDifference(now).map(\.rangeValue)
        guard !changed.isEmpty else { return }
        store(new)
        if hasHints, let ts = textView.textStorage { // a hint inside would keep its gap on the folded line
            ts.beginEditing()
            for f in new where !old.contains(NSValue(range: f)) { ts.removeAttribute(.kern, range: f); ts.removeAttribute(.lideHint, range: f) }
            ts.endEditing()
        }
        relayout(changed.reduce(changed[0]) { NSUnionRange($0, $1) })
        let caret = textView.selectedRange().location
        if let f = foldHiding(caret), caret > f.location { textView.setSelectedRange(NSRange(location: f.location, length: 0)) }
    }

    private func relayout(_ r: NSRange) {
        let r = NSIntersectionRange(NSRange(location: r.location, length: r.length + 1), NSRange(location: 0, length: ns.length))
        for lm in textView.textStorage?.layoutManagers ?? [] { // the split's view too
            lm.invalidateGlyphs(forCharacterRange: r, changeInLength: 0, actualCharacterRange: nil)
            lm.invalidateLayout(forCharacterRange: r, actualCharacterRange: nil)
            lm.firstTextView?.needsDisplay = true
            (lm.firstTextView?.enclosingScrollView?.verticalRulerView)?.needsDisplay = true
        }
    }

    /// From didProcessEditing: folds after the edit move, folds it touches open.
    func foldsEdited(_ range: NSRange, delta: Int) {
        guard !folds.isEmpty else { return }
        let a = range.location, b = NSMaxRange(range) - delta // the edit's old range
        var keep: [NSRange] = [], opened: [NSRange] = []
        for f in folds {
            if b <= f.location { keep.append(NSRange(location: f.location + delta, length: f.length)) }
            else if a >= NSMaxRange(f) { keep.append(f) }
            else { opened.append(NSRange(location: f.location, length: max(0, f.length + delta))) }
        }
        store(keep)
        if !opened.isEmpty { DispatchQueue.main.async { [weak self] in opened.forEach { self?.relayout($0) } } } // not inside the storage's own edit
    }

    // MARK: layout manager delegate

    func layoutManager(_ lm: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes ci: UnsafePointer<Int>, font: NSFont, forGlyphRange r: NSRange) -> Int {
        guard !outerFolds.isEmpty, r.length > 0 else { return 0 }
        let first = ci[0], last = ci[r.length - 1]
        let o = outerFolds
        var lo = 0, hi = o.count // the last fold starting at or before last must reach past first
        while lo < hi { let m = (lo + hi) / 2; if o[m].location <= last { lo = m + 1 } else { hi = m } }
        guard lo > 0, NSMaxRange(o[lo - 1]) > first else { return 0 }
        var p = Array(UnsafeBufferPointer(start: props, count: r.length))
        for k in 0..<r.length where isHidden(ci[k]) { p[k] = .null }
        p.withUnsafeBufferPointer { lm.setGlyphs(glyphs, properties: $0.baseAddress!, characterIndexes: ci, font: font, forGlyphRange: r) }
        return r.length
    }

    /// A hidden line break must not break the line.
    func layoutManager(_ lm: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt i: Int) -> NSLayoutManager.ControlCharacterAction {
        !isHidden(i) ? action : .zeroAdvancement
    }

    /// Every region, nested ones too, in one pass: a stack of open headers.
    func allFoldRegions() -> [NSRange] {
        var out: [NSRange] = [], stack: [(line: Int, col: Int, last: Int)] = []
        func close(_ h: (line: Int, col: Int, last: Int)) { if h.last > h.line { let a = lineEnd(h.line); out.append(NSRange(location: a, length: lineEnd(h.last) - a)) } }
        for l in 0..<starts.count {
            guard let c = indentCols(l) else { continue }
            while let top = stack.last, top.col >= c { close(stack.removeLast()) }
            for k in stack.indices { stack[k].last = l }
            stack.append((l, c, l))
        }
        stack.forEach(close)
        return out
    }
}

extension EditorArea {
    /// Fold the innermost region holding the caret: its own line when that folds, else the nearest shallower line above.
    func foldAtCaret() {
        guard let d = current, d.viewer == nil else { return }
        let l = Doc.lineIndex(d.starts, d.textView.selectedRange().location)
        var h = l
        if !d.foldable(l) || d.fold(onLine: l) != nil {
            let c = d.indentCols(l) ?? Int.max
            h = -1
            for k in stride(from: l - 1, through: 0, by: -1) { if let kc = d.indentCols(k), kc < c, d.fold(onLine: k) == nil { h = k; break } }
        }
        guard h >= 0, let r = d.foldRegion(h) else { NSSound.beep(); return }
        d.setFolds(d.folds + [r])
    }

    /// Open the fold on the caret's line, or the one around it.
    func unfoldAtCaret() {
        guard let d = current else { return }
        let caret = d.textView.selectedRange().location
        let f = d.fold(onLine: Doc.lineIndex(d.starts, caret)) ?? d.folds.last { $0.location <= caret && caret <= NSMaxRange($0) }
        guard let f else { NSSound.beep(); return }
        d.setFolds(d.folds.filter { $0 != f })
    }

    func foldAll() { if let d = current, d.viewer == nil, !d.large { d.setFolds(d.allFoldRegions()) } }
    func unfoldAll() { current?.setFolds([]) }

    /// The caret went into folded text (arrow keys, find, a jump): open what hides it.
    func revealCaret(_ d: Doc) {
        guard !d.folds.isEmpty else { return }
        let caret = d.textView.selectedRange().location
        let open = d.folds.filter { $0.location < caret && caret < NSMaxRange($0) }
        if !open.isEmpty { d.setFolds(d.folds.filter { !open.contains($0) }) }
    }

    func toggleFold(_ d: Doc, line: Int) {
        if let f = d.fold(onLine: line) { d.setFolds(d.folds.filter { $0 != f }) }
        else if let r = d.foldRegion(line) { d.setFolds(d.folds + [r]) }
    }
}

extension EditorTextView {
    /// "⋯" after each folded header in view.
    func drawFoldMarkers(in rect: NSRect) {
        guard let d = doc, !d.folds.isEmpty, let lm = layoutManager, let tc = textContainer else { return }
        let o = textContainerOrigin, pal = Style.pal(effectiveAppearance)
        let vis = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc), actualGlyphRange: nil)
        var k = d.firstFold(from: vis.location)
        while k < d.folds.count, d.folds[k].location <= NSMaxRange(vis) {
            let f = d.folds[k]
            k += 1
            guard f.location > 0, !d.isHidden(f.location - 1) else { continue }
            let r = foldMarkerRect(f, lm, o)
            guard r.intersects(rect) else { continue }
            NSColor(white: pal.dark ? 1 : 0, alpha: 0.1).setFill()
            NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            let s = "⋯" as NSString, attrs: [NSAttributedString.Key: Any] = [.font: font ?? Prefs.font, .foregroundColor: pal.lineNo]
            let size = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2), withAttributes: attrs)
        }
    }

    func foldMarkerRect(_ f: NSRange, _ lm: NSLayoutManager, _ o: NSPoint) -> NSRect {
        let used = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: f.location - 1), effectiveRange: nil)
        let cw = doc?.charWidth ?? 7
        return NSRect(x: used.maxX + o.x + cw * 0.5, y: used.minY + o.y + 2, width: cw * 2.5, height: max(0, used.height - 4))
    }

    /// A click on "⋯" opens that fold.
    func clickFoldMarker(_ e: NSEvent) -> Bool {
        guard let d = doc, !d.folds.isEmpty, let lm = layoutManager else { return false }
        let p = convert(e.locationInWindow, from: nil), o = textContainerOrigin
        let line = Doc.lineIndex(d.starts, min(characterIndexForInsertion(at: p), d.ns.length))
        guard let f = d.fold(onLine: line), f.location > 0, foldMarkerRect(f, lm, o).contains(p) else { return false }
        d.setFolds(d.folds.filter { $0 != f })
        return true
    }
}
