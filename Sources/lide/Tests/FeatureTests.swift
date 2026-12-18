import AppKit

/// Go back / forward, and the other editor features added with it.
func featuresSelfTest() {
    let wasActive = Bench.active
    Bench.active = true
    defer { Bench.active = wasActive }
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-features-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let ua = dir.appendingPathComponent("a.go"), ub = dir.appendingPathComponent("b.go")
    try? "package a\n\nfunc A() {}\n".write(to: ua, atomically: true, encoding: .utf8)
    try? "package b\n\nfunc B() {}\n".write(to: ub, atomically: true, encoding: .utf8)
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    func rng(_ l: Int, _ c: Int) -> LSPRange { LSPRange(start: LSPPosition(line: l, col: c), end: LSPPosition(line: l, col: c)) }

    // go back / forward
    area.open(ua)
    let a = area.current!
    a.textView.setSelectedRange(NSRange(location: 5, length: 0))
    area.jump(to: LSPLocation(url: ub, range: rng(2, 5)))
    let b = area.current!
    precondition(b !== a && b.textView.selectedRange().location == 16, "jumped to b: \(b.textView.selectedRange())")
    area.goTo(line: 1, column: 3)
    precondition(b.textView.selectedRange().location == 2, "go to line")
    area.goBack()
    precondition(area.current === b && b.textView.selectedRange().location == 16, "back: before go to line")
    area.goBack()
    precondition(area.current === a && a.textView.selectedRange().location == 5, "back: before the jump")
    area.goForward()
    precondition(area.current === b && b.textView.selectedRange().location == 16, "forward")
    area.goForward()
    precondition(b.textView.selectedRange().location == 2, "forward again")
    area.close(a)
    area.goBack(); area.goBack()
    precondition(area.current?.url.lastPathComponent == "a.go" && area.current?.textView.selectedRange().location == 5, "back into a closed file opens it")
    // symbol highlight: decode, boxes kept while the caret stays on the name, dropped on an edit
    let hl = LSPDecode.highlights([["range": ["start": ["line": 0, "character": 1], "end": ["line": 0, "character": 3]], "kind": 2], ["kind": 1]])
    precondition(hl.count == 1 && hl[0].end.col == 3, "highlights decode: \(hl)")
    let cur = area.current!, ctv = cur.textView as! EditorTextView
    ctv.setSelectedRange(NSRange(location: 1, length: 0))
    ctv.setSymbolMarks([NSRange(location: 0, length: 7), NSRange(location: 20, length: 1)])
    ctv.setSelectedRange(NSRange(location: 3, length: 0))
    precondition(ctv.symbolMarks.count == 2, "caret still on the name: boxes stay")
    ctv.setSelectedRange(NSRange(location: 9, length: 0))
    precondition(ctv.symbolMarks.isEmpty, "caret left the name: boxes go")
    ctv.setSymbolMarks([NSRange(location: 0, length: 7)])
    ctv.insertText("x", replacementRange: NSRange(location: 0, length: 0))
    precondition(ctv.symbolMarks.isEmpty, "an edit drops the boxes")
    inlayHintsSelfTest(area)
    foldSelfTest(area)
    splitSelfTest(area)
    gitFeaturesSelfTest(area, dir)
    print("features selftest ok")
}
