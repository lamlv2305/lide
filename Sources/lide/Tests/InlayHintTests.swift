import AppKit

/// Inlay hints: decode, the gap is real layout, typing and edits never copy a hint, the text and undo stay clean.
func inlayHintsSelfTest(_ area: EditorArea) {
    let hs = LSPDecode.inlayHints([
        ["position": ["line": 0, "character": 5], "label": "x:", "paddingRight": true],
        ["position": ["line": 0, "character": 9], "label": [["value": ": "], ["value": "int"]], "kind": 1],
        ["position": ["line": 0, "character": 1], "label": ""],
    ])
    precondition(hs.count == 2 && hs[1].label == ": int" && hs[0].padRight, "hints decode: \(hs)")

    let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-hints-\(getpid()).go")
    try? "f(a, b)\nvar y = 1\n".write(to: u, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: u) }
    guard let d = area.open(u), let tv = d.textView as? EditorTextView, let lm = tv.layoutManager, let tc = tv.textContainer else { preconditionFailure("open") }
    func xOf(_ i: Int) -> CGFloat { lm.location(forGlyphAt: lm.glyphIndexForCharacter(at: i)).x }
    let before = xOf(2)
    let all = NSRange(location: 0, length: d.ns.length)
    d.setHints([LSPInlayHint(pos: LSPPosition(line: 0, col: 2), label: "a:", padLeft: false, padRight: true),
                LSPInlayHint(pos: LSPPosition(line: 1, col: 0), label: "line start", padLeft: false, padRight: false)], in: all)
    lm.ensureLayout(for: tc)
    let mark = tv.textStorage!.attribute(.lideHint, at: 1, effectiveRange: nil) as? HintMark
    precondition(mark?.label == "a:" && xOf(2) - before >= mark!.width - 0.5, "the gap is real layout: \(before) -> \(xOf(2))")
    precondition(tv.textStorage!.attribute(.lideHint, at: 7, effectiveRange: nil) == nil, "a hint at a line start is skipped")
    precondition(!d.dirty && d.ns as String == "f(a, b)\nvar y = 1\n", "hints are not text")

    // typing right after the hinted character, and an edit through applyEdits: the new text has no gap
    tv.setSelectedRange(NSRange(location: 2, length: 0))
    tv.insertText("z", replacementRange: tv.selectedRange())
    precondition(tv.textStorage!.attribute(.kern, at: 2, effectiveRange: nil) == nil && tv.textStorage!.attribute(.lideHint, at: 1, effectiveRange: nil) != nil,
                 "typed text takes no gap; the hint stays on its character")
    _ = applyEdits(tv, [(NSRange(location: 1, length: 0), "QQ")])
    precondition(tv.textStorage!.attribute(.kern, at: 1, effectiveRange: nil) == nil && tv.textStorage!.attribute(.kern, at: 2, effectiveRange: nil) == nil, "server text takes no gap")
    d.setHints([], in: NSRange(location: 0, length: d.ns.length))
    precondition(tv.textStorage!.attribute(.kern, at: 3, effectiveRange: nil) == nil, "cleared")
    d.dirty = false // closing an edited tab would ask to save
    area.close(d)
}
