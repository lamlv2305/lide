import AppKit

/// Split Editor: one text, two views; edits on the right reach the file, its undo and its colors; closing cleans up.
func splitSelfTest(_ area: EditorArea) {
    let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-split-\(getpid()).go")
    try? "package s\n\nfunc S() int { return 1 }\n".write(to: u, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: u) }
    guard let d = area.open(u) else { preconditionFailure("open") }
    let end = Date() + 5
    while d.syntax.ts == nil && Date() < end { RunLoop.main.run(until: Date() + 0.01) }
    area.toggleSplit()
    guard let p = area.splitPane else { preconditionFailure("split opened") }
    precondition(p.doc === d && p.textView.string == d.ns as String && d.textView.textStorage!.layoutManagers.count == 2, "a second view on the same text")
    precondition(p.view.superview === area.host && d.scroll.frame.width < area.host.bounds.width, "left and right halves")
    let lm = p.textView.layoutManager!
    precondition(lm.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) != nil, "the right side has colors")

    let ver = d.version
    p.textView.setSelectedRange(NSRange(location: 0, length: 0))
    p.textView.insertText("// x\n", replacementRange: NSRange(location: 0, length: 0))
    precondition((d.ns as String).hasPrefix("// x\npackage") && d.dirty && d.version > ver, "an edit on the right is an edit of the file")
    RunLoop.main.run(until: Date() + 0.02)
    d.undo.undo()
    precondition((d.ns as String).hasPrefix("package"), "one undo history")

    if let other = area.docs.first(where: { $0 !== d }) { // the left side switches tabs, the right side keeps its file
        area.show(other)
        precondition(area.splitPane?.doc === d && p.view.superview === area.host && other.scroll.frame.width < area.host.bounds.width, "two files side by side")
        area.show(d)
    }
    // a hint gap is in the shared text: the right side makes room too
    let plm = p.textView.layoutManager!, ptc = p.textView.textContainer!
    plm.ensureLayout(for: ptc)
    let x0 = plm.location(forGlyphAt: plm.glyphIndexForCharacter(at: 9)).x
    d.setHints([LSPInlayHint(pos: LSPPosition(line: 0, col: 9), label: "hint", padLeft: false, padRight: false)], in: NSRange(location: 0, length: d.ns.length))
    plm.ensureLayout(for: ptc)
    precondition(plm.location(forGlyphAt: plm.glyphIndexForCharacter(at: 9)).x > x0 + 5 && d.hasHints, "hint gap on the right side too")
    d.setHints([], in: NSRange(location: 0, length: d.ns.length))
    // Save with the right side focused saves the right side's file, even when the left shows another tab
    if let other = area.docs.first(where: { $0 !== d && $0.readOnlyReason == nil }) {
        area.show(other)
        p.textView.window?.makeFirstResponder(p.textView)
        precondition(area.focused === d, "focus on the right: its file")
        p.textView.insertText("// saved\n", replacementRange: NSRange(location: 0, length: 0))
        let otherDirty = other.dirty
        area.saveCurrent()
        precondition(!d.dirty && other.dirty == otherDirty && (try? String(contentsOf: u, encoding: .utf8))?.hasPrefix("// saved") == true, "saved the right side's file")
        area.show(d)
    }
    area.toggleSplit()
    precondition(area.splitPane == nil && d.textView.textStorage!.layoutManagers.count == 1 && abs(d.scroll.frame.width - area.host.bounds.width) < 1, "same file again: closed")
    area.toggleSplit()
    d.dirty = false
    area.close(d)
    precondition(area.splitPane == nil, "closing the file closes its split")
    print("split selftest ok")
}
