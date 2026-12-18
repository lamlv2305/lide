import AppKit

/// Folding: regions by indent, hidden lines take no height, the caret and edits open folds, folds move with edits above them.
func foldSelfTest(_ area: EditorArea) {
    let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-fold-\(getpid()).go")
    let text = "func a() {\n    x := 1\n    if x {\n        y()\n    }\n}\n\nfunc b() {}\n"
    try? text.write(to: u, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: u) }
    guard let d = area.open(u), let lm = d.textView.layoutManager, let tc = d.textView.textContainer else { preconditionFailure("open") }
    let s = d.starts
    func y(_ line: Int) -> CGFloat { lm.ensureLayout(for: tc); return lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: d.starts[line]), effectiveRange: nil).minY }
    let lh = y(1) - y(0)

    precondition(d.foldRegion(0) == NSRange(location: d.lineEnd(0), length: d.lineEnd(4) - d.lineEnd(0)), "region: to the last deeper line")
    precondition(d.foldRegion(1) == nil && d.foldRegion(7) == nil && d.foldable(0) && d.foldable(2) && !d.foldable(3), "only lines with deeper lines below fold")
    precondition(d.allFoldRegions().count == 2, "fold all: both regions: \(d.allFoldRegions())")

    d.textView.setSelectedRange(NSRange(location: s[3] + 9, length: 0)) // in "y()"
    area.foldAtCaret()
    precondition(d.folds == [d.foldRegion(2)!], "fold at the caret: the innermost region")
    precondition(d.textView.selectedRange().location == d.lineEnd(2), "the caret moved out of the fold")
    precondition(abs(y(4) - y(2) - lh) < 0.5 && d.isHidden(s[3]), "the folded line takes no height: \(y(2)) \(y(4))")

    area.unfoldAll()
    d.setFolds([d.foldRegion(0)!])
    precondition(abs(y(5) - y(0) - lh) < 0.5, "outer fold: the closing line comes right after the header")
    applyEdits(d.textView, [(NSRange(location: 0, length: 0), "// c\n")])
    precondition(d.folds.count == 1 && d.folds[0].location == d.lineEnd(1) && d.isHidden(d.starts[2]), "a fold moves with an edit above it: \(d.folds)")
    applyEdits(d.textView, [(NSRange(location: d.starts[3], length: 0), "z")])
    precondition(d.folds.isEmpty, "an edit inside opens the fold")
    RunLoop.main.run(until: Date() + 0.05)
    precondition(abs(y(3) - y(2) - lh) < 0.5, "opened lines take their height again")

    d.setFolds([d.foldRegion(1)!])
    d.textView.setSelectedRange(NSRange(location: d.starts[2] + 2, length: 0)) // in "    x := 1", folded under "func a() {"
    precondition(d.folds.isEmpty, "the caret landing in a fold opens it")
    area.foldAll()
    // a hint inside a fold gets no gap: the header line keeps its width
    let header = d.lineEnd(1), inside = d.starts[2] + 6
    let before = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: header - 1), effectiveRange: nil).width
    let p2 = d.position(inside)
    d.setHints([LSPInlayHint(pos: LSPPosition(line: p2["line"]!, col: p2["character"]!), label: "hidden:", padLeft: false, padRight: false)], in: NSRange(location: 0, length: d.ns.length))
    lm.ensureLayout(for: tc)
    precondition(d.isHidden(inside - 1) && d.textView.textStorage!.attribute(.lideHint, at: inside - 1, effectiveRange: nil) == nil, "no hint in folded text")
    precondition(abs(lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: header - 1), effectiveRange: nil).width - before) < 0.5, "folded header keeps its width")
    area.unfoldAll()
    d.dirty = false
    area.close(d)
    print("fold selftest ok")
}
