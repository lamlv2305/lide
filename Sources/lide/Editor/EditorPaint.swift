import AppKit

extension EditorArea {
    // MARK: git change bars

    /// Fetch git's staged copy in the background, then diff. Files over 1 MB get no bars.
    func loadBase(_ d: Doc) {
        let url = d.url
        guard d.loaded, d.textView.textStorage!.length <= 1_000_000 else { return }
        DispatchQueue.global(qos: .utility).async {
            let text = GitStatus.stagedText(url)
            let hashes = text.map(hashLines)
            let lines = text.map { $0.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).map(String.init) }
            DispatchQueue.main.async {
                d.base = hashes
                d.baseLines = lines
                self.diffMarks(d)
            }
        }
    }

    func reloadBases() { docs.forEach(loadBase) }

    func diffMarks(_ d: Doc) {
        guard let base = d.base else {
            if d.marks != LineMarks() { d.marks = LineMarks(); d.gutter?.needsDisplay = true }
            return
        }
        let text = d.textView.string, version = d.version
        DispatchQueue.global(qos: .userInitiated).async {
            let m = lineDiff(base, hashLines(text))
            DispatchQueue.main.async {
                guard d.version == version else { return }
                d.barsLatency = Date().timeIntervalSince(d.editedAt)
                d.marks = m
                d.gutter?.needsDisplay = true
            }
        }
    }

    /// Select line/col/len (1-based line, UTF-16 col) in the current doc. rg read the disk, so clamp to the buffer.
    /// While the file still streams in the line table is short, so the jump waits for the load.
    func select(line: Int, col: Int, len: Int) {
        guard let d = current else { return }
        whenLoaded(d) { [weak d] in
            guard let d else { return }
            let starts = d.starts, length = d.ns.length
            let loc = min(starts[min(max(line - 1, 0), starts.count - 1)] + col, length)
            let r = NSRange(location: loc, length: min(len, length - loc))
            d.textView.setSelectedRange(r)
            d.textView.scrollRangeToVisible(r)
            d.textView.showFindIndicator(for: r)
        }
    }
}

extension EditorArea {
    func show(_ d: Doc) {
        if current !== d { closePopups() }
        host.subviews.forEach { $0.removeFromSuperview() }
        if let v = d.viewer {
            v.frame = host.bounds
            v.autoresizingMask = [.width, .height]
            host.addSubview(v)
            layoutSplit(v)
            ((v as? NSScrollView)?.documentView)?.frame = NSRect(origin: .zero, size: (v as! NSScrollView).contentSize)
            current = d
            v.window?.makeFirstResponder(v)
            updateTabs()
            docShown(d)
            return
        }
        d.scroll.frame = host.bounds
        d.scroll.autoresizingMask = [.width, .height]
        host.addSubview(d.scroll)
        layoutSplit(d.scroll)
        d.fitWidth()
        if !d.placed { // first show: start at the left edge, next to the gutter
            d.placed = true
            d.scroll.tile()
            let clip = d.scroll.contentView
            clip.scroll(to: NSPoint(x: -clip.contentInsets.left, y: clip.bounds.origin.y))
            d.scroll.reflectScrolledClipView(clip)
            if d.textView.selectedRange().location > 0 { d.textView.scrollRangeToVisible(d.textView.selectedRange()) } // a restored caret
        }
        current = d
        d.textView.window?.makeFirstResponder(d.textView)
        updateTabs()
        docShown(d)
    }

    /// The palette changed without an appearance change. Syntax colors are fixed temporary attributes, so repaint them:
    /// the lines around the screen now, the rest when scrolled to (painted is reset, onScroll compares it).
    func themeChanged() {
        for d in docs {
            let tv = d.textView
            tv.backgroundColor = Theme.background
            tv.insertionPointColor = Theme.text
            tv.selectedTextAttributes = [.backgroundColor: Theme.selection]
            d.scroll.backgroundColor = Theme.background
            d.painted = NSRange(location: 0, length: 0)
            paint(d)
            d.gutter?.needsDisplay = true
            tv.needsDisplay = true
        }
        closePopups()
        splitPane?.refresh()
        minimap.redrawAll()
        if let d = current { paintMatches(d) }
    }

    /// Colors for Markdown (regex). Whole file, or for large files only the lines around the screen.
    /// The regex runs off the main thread when the range is big; colors are applied on main.
    /// Languages with a grammar go through paintSyntax.
    func paint(_ d: Doc) {
        if splitPane?.doc === d { paintPane() }
        if d.lang?.pack.ts != nil { paintSyntax(d); return }
        guard let ts = d.textView.textStorage else { return }
        let t0 = Date()
        var range = d.isLarge ? d.paintWindow() : NSRange(location: 0, length: ts.length)
        if d.isLarge { // a block comment or code fence that opened above the window keeps its color
            let s = Self.blockStart(d.ns, before: range.location, lang: d.lang)
            range = NSRange(location: s, length: NSMaxRange(range) - s)
        }
        let text = d.ns.substring(with: range)
        let version = d.version, lang = d.lang
        let apply = { [weak d] (spans: [(NSRange, NSColor)]) in
            guard let d, d.version == version, NSMaxRange(range) <= ts.length else { return } // stale: a newer paint follows
            // temporary attributes: no edit notifications, no undo entries, text storage stays untouched
            guard let lm = d.textView.layoutManager else { return }
            lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            for (r, c) in spans { lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: NSRange(location: r.location + range.location, length: r.length)) }
            for (r, t) in d.tokens where r.location >= range.location && NSMaxRange(r) <= NSMaxRange(range) {
                if let c = Theme.token(t) { lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: r) }
            }
            d.painted = range
            d.map?.invalidate(d, range)
            trace("  paint \(range.length) of \(ts.length) chars", since: t0)
        }
        if range.length < 50_000 { // small: do it now, no flash of plain text
            apply(lang.map { Highlighter.spans(text, $0) } ?? [])
        } else {
            DispatchQueue.global(qos: .userInitiated).async {
                let spans = lang.map { Highlighter.spans(text, $0) } ?? []
                DispatchQueue.main.async { apply(spans) }
            }
        }
    }

    /// Where the regex colors must start so that text at loc is colored right: an unclosed /* (C, C++) or an open ``` fence (Markdown)
    /// above loc, else loc. C and C++ look back 20k characters (a 500k look back cost 5 ms a keystroke on a 1.5 MB file);
    /// Markdown counts fences from the top (0.6 ms a keystroke on a 600 KB file). ponytail: a longer C comment above the screen is colored wrong, as before.
    static func blockStart(_ ns: NSString, before loc: Int, lang: Lang?) -> Int {
        let lo = max(0, loc - 20_000), back = NSRange(location: lo, length: loc - lo)
        switch lang {
        case .c?, .cpp?:
            let open = ns.range(of: "/*", options: [.literal, .backwards], range: back)
            guard open.location != NSNotFound else { return loc }
            let close = ns.range(of: "*/", options: [.literal, .backwards], range: back)
            return close.location != NSNotFound && close.location > open.location ? loc : ns.lineRange(for: open).location // a /* in a // line or a string: the line repaints whole
        case .md?:
            let fences = Self.fence.matches(in: ns as String, range: NSRange(location: 0, length: loc)) // from the top: an odd count means inside a fence
            return fences.count % 2 == 1 ? fences.last!.range.location : loc
        default:
            return loc
        }
    }
    private static let fence = try! NSRegularExpression(pattern: "^```", options: .anchorsMatchLines)

    /// Tree-sitter colors, on main: the lines around the screen, or after an edit only the changed lines in view.
    /// LSP semantic tokens go on top. Not ready yet (first parse running) or large file: plain text.
    private func paintSyntax(_ d: Doc) {
        guard let t = d.syntax.ts ?? d.syntax.quick, let lm = d.textView.layoutManager else { return }
        let t0 = Date()
        let length = d.textView.textStorage!.length
        let ranges: [NSRange]
        if d.syntax.repaint.isEmpty {
            let w = d.paintWindow(margin: d.syntax.ts == nil ? 0 : 3000) // quick parse: just the screen, a wider repaint costs a stall while the file loads
            d.painted = w
            ranges = [w]
        } else {
            ranges = d.takeRepaint()
        }
        let pal = Style.pal(d.textView.effectiveAppearance)
        var cache: [String: NSColor] = [:]
        for r in ranges {
            lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: r)
            for (cr, name) in t.highlight(r) where NSMaxRange(cr) <= length {
                let c = cache[name] ?? pal.color(for: name)
                cache[name] = c
                lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: cr)
            }
            for (tr, tt) in d.tokens where tr.location >= r.location && NSMaxRange(tr) <= NSMaxRange(r) {
                if let c = captureForToken(tt).flatMap(pal.known) { lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: tr) }
            }
        }
        for r in ranges { d.map?.invalidate(d, r) }
        trace("  syntax paint \(ranges.map(\.length)) of \(length) chars", since: t0)
    }
}
