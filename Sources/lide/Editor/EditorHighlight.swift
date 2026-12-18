import AppKit

// The caret rests on a name: a soft box on every place of that name in the file, from the server (textDocument/documentHighlight).

extension EditorArea {
    /// The caret moved: keep the boxes while it stays on a boxed name, else drop them and ask again once it rests.
    func symbolHighlightSoon(_ d: Doc) {
        ui.highlightWork?.cancel()
        guard let tv = d.textView as? EditorTextView else { return }
        let sel = tv.selectedRange()
        if sel.length == 0, tv.symbolMarks.contains(where: { $0.location <= sel.location && sel.location <= NSMaxRange($0) }) { return }
        tv.setSymbolMarks([])
        guard sel.length == 0, tv.selectedRanges.count == 1, d.isWordChar(at: sel.location) || d.isWordChar(at: sel.location - 1),
              d.loaded, !d.large, let c = d.lsp, c.supports("documentHighlightProvider") else { return }
        let w = DispatchWorkItem { [weak self, weak d] in
            guard let self, let d, self.current === d else { return }
            let ver = d.version, at = d.textView.selectedRange().location
            let p = d.position(at)
            c.documentHighlight(url: d.url, line: p["line"] ?? 0, col: p["character"] ?? 0) { [weak d] rs in
                guard let d, d.version == ver, d.textView.selectedRange().location == at else { return }
                (d.textView as? EditorTextView)?.setSymbolMarks(rs.map(d.nsRange).filter { $0.length > 0 })
            }
        }
        ui.highlightWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
    }
}

extension EditorTextView {
    func setSymbolMarks(_ rs: [NSRange]) {
        guard rs != symbolMarks else { return }
        symbolMarks = rs
        setNeedsDisplay(visibleRect)
    }

    /// Drawn under the text and the selection; only the boxes in view are laid out.
    func drawSymbolMarks(in rect: NSRect) {
        guard !symbolMarks.isEmpty, let lm = layoutManager, let tc = textContainer, let len = textStorage?.length else { return }
        let o = textContainerOrigin
        let vis = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc), actualGlyphRange: nil)
        let dark = Style.pal(effectiveAppearance).dark
        NSColor(white: dark ? 1 : 0, alpha: dark ? 0.12 : 0.08).setFill()
        for r in symbolMarks where NSMaxRange(r) <= len && NSIntersectionRange(r, vis).length > 0 {
            let g = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            lm.enumerateEnclosingRects(forGlyphRange: g, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { b, _ in
                NSBezierPath(roundedRect: b.offsetBy(dx: o.x, dy: o.y), xRadius: 2, yRadius: 2).fill()
            }
        }
    }
}
