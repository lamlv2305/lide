import AppKit

/// Fixes from the final review: jump while streaming, stale completion range, BOM, Find Next off main, first colors of a big file.
func reviewSelfTest() {
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    let wasActive = Bench.active
    Bench.active = true // no LSP
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-review-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; try? FileManager.default.removeItem(at: dir) }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    win.contentView?.layoutSubtreeIfNeeded()
    func make(_ name: String, _ s: String) -> URL { let u = dir.appendingPathComponent(name); try? s.write(to: u, atomically: true, encoding: .utf8); return u }

    // jump while the file still streams in lands on the right line
    var s = ""
    for i in 0..<60000 { s += "line \(i) of the file\n" }
    area.open(make("b.txt", s))
    var d = area.current!
    precondition(!d.loaded, "the file is bigger than the first chunk, so it is still streaming")
    area.select(line: 50000, col: 0, len: 4)
    spin(20) { d.loaded && d.textView.selectedRange().length == 4 }
    let sel = d.textView.selectedRange()
    precondition(Doc.lineIndex(d.starts, sel.location) + 1 == 50000 && sel.length == 4, "select while streaming: line \(Doc.lineIndex(d.starts, sel.location) + 1)")

    // completion accepted after typing on: the server's range [0,2) is stale, "fmt" replaces "fmt", not "fmtt"
    area.open(make("a.txt", "fm\n"))
    d = area.current!
    let tv = d.textView
    tv.setSelectedRange(NSRange(location: 2, length: 0))
    let edit = (range: LSPRange(start: LSPPosition(line: 0, col: 0), end: LSPPosition(line: 0, col: 2)), newText: "fmt")
    area.ui.items = [LSPCompletionItem(label: "fmt", kind: 9, detail: nil, insertText: "fmt", edit: edit, sortText: "fmt")]
    area.ui.wordStart = 0
    area.ui.incomplete = false
    area.refilterCompletion(d)
    tv.insertText("t", replacementRange: tv.selectedRange())
    area.acceptCompletion(0)
    precondition(d.ns as String == "fmt\n", "stale completion range: \((d.ns as String).debugDescription)")
    // text on the next line is never swallowed
    area.open(make("a2.txt", "fm\nxyz\n"))
    d = area.current!
    d.textView.setSelectedRange(NSRange(location: 2, length: 0))
    area.ui.items = [LSPCompletionItem(label: "fmt", kind: 9, detail: nil, insertText: "fmt", edit: edit, sortText: "fmt")]
    area.ui.shown = area.ui.items
    area.acceptCompletion(0)
    precondition(d.ns as String == "fmt\nxyz\n", "completion at line end: \((d.ns as String).debugDescription)")

    // a UTF-8 byte order mark comes back on save
    let bom = dir.appendingPathComponent("bom.txt")
    try? (Data([0xEF, 0xBB, 0xBF]) + Data("hello\r\n".utf8)).write(to: bom)
    area.open(bom)
    d = area.current!
    d.textView.insertText("Z", replacementRange: NSRange(location: d.ns.length, length: 0))
    area.saveCurrent()
    precondition([UInt8]((try? Data(contentsOf: bom)) ?? Data()) == [0xEF, 0xBB, 0xBF] + Array("hello\r\nZ".utf8), "BOM kept on save")
    let plain = make("nobom.txt", "x\n")
    area.open(plain)
    d = area.current!
    d.textView.insertText("Z", replacementRange: NSRange(location: 0, length: 0))
    area.saveCurrent()
    precondition([UInt8]((try? Data(contentsOf: plain)) ?? Data()) == Array("Zx\n".utf8), "no BOM added")

    // Find Next in a big file works off the main thread and still lands on the next match
    var big = ""
    big.reserveCapacity(10 << 20)
    for i in 0..<400_000 { big += "row \(i) the end of it\n" }
    area.open(make("big.txt", big))
    d = area.current!
    precondition(d.large, "over 8 MB")
    let gutterAtOpen = d.gutter?.ruleThickness
    spin(60) { d.loaded }
    precondition(d.expectedLines > 0 && d.gutter?.ruleThickness == gutterAtOpen, "gutter sized for the whole file at open, no widening mid-load: \(String(describing: gutterAtOpen)) -> \(String(describing: d.gutter?.ruleThickness))")
    area.showFind()
    area.findBar.set(query: "the")
    area.runFind()
    let from = d.ns.length / 2
    d.textView.setSelectedRange(NSRange(location: from, length: 0))
    area.findNext()
    spin(10) { d.textView.selectedRange().location >= from && d.textView.selectedRange().length == 3 }
    let hit = d.textView.selectedRange()
    precondition(hit.location >= from && hit.length == 3 && d.ns.substring(with: hit) == "the", "find next in a large file: \(hit)")
    // the search window starts mid-line: ^ must not match at the cut
    area.findBar.setRegex(true)
    area.findBar.set(query: "^.")
    let cut = hit.location + 1 // between "t" and "he"
    d.textView.setSelectedRange(NSRange(location: cut, length: 0))
    area.findNext()
    spin(10) { d.textView.selectedRange().length == 1 }
    let lineHit = d.textView.selectedRange()
    precondition(lineHit.length == 1 && lineHit.location > cut && d.ns.character(at: lineHit.location - 1) == 10 && d.ns.substring(with: lineHit) == "r", "^ in a large-file window: \(lineHit)")
    area.findBar.setRegex(false)
    area.closeFind()

    // a big TS file has colors on its first screen before the load is done
    var ts = ""
    let unit = "export function f(a: number, b: string): Promise<void> { const x = [1, 2, 3].map((n) => n * 2); return g(\"s\" + b, x) }\n"
    while ts.utf8.count < 600_000 { ts += unit }
    area.open(make("first.ts", ts))
    d = area.current!
    precondition(!d.loaded && d.syntax.ts == nil && d.syntax.quick != nil, "quick parse is ready while the load runs")
    var run = NSRange(location: 0, length: 0)
    precondition(d.textView.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: &run) != nil && d.painted.length > 0, "first screen is colored")
    spin(60) { d.loaded && d.syntax.ts != nil }
    precondition(d.syntax.ts != nil && d.syntax.quick == nil, "the full parse replaces the quick one")

    // the caret starts at the top, also after the rest streamed in
    area.open(make("top.ts", ts))
    d = area.current!
    precondition(d.textView.selectedRange() == NSRange(location: 0, length: 0), "caret at the top on open: \(d.textView.selectedRange())")
    // an edit before the full parse drops the prefix tree
    precondition(d.syntax.ts == nil && d.syntax.quick != nil, "prefix tree present")
    d.syntaxEdited(NSRange(location: 0, length: 1), delta: 1)
    precondition(d.syntax.quick == nil, "early edit drops the stale prefix tree")
    spin(60) { d.loaded }
    precondition(d.textView.selectedRange() == NSRange(location: 0, length: 0), "caret still at the top after the load: \(d.textView.selectedRange())")
    area.open(make("tiny.txt", "a\nb\n"))
    precondition(area.current!.textView.selectedRange() == NSRange(location: 0, length: 0), "caret at the top of a small file")
}

/// Find and Replace: one match, all matches with regex groups, undo, the LSP feed, and the places it must stay off.
func replaceSelfTest() {
    let wasActive = Bench.active
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-replace-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; try? FileManager.default.removeItem(at: dir) }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    win.contentView?.layoutSubtreeIfNeeded()
    func make(_ name: String, _ s: String) -> URL { let u = dir.appendingPathComponent(name); try? s.write(to: u, atomically: true, encoding: .utf8); return u }
    let src = "package x\n\nfunc a() int { return 1 }\nfunc b() int { return 2 }\n// foo foo\n"
    area.open(make("r.go", src))
    let d = area.current!, tv = d.textView
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    spin(10) { d.syntax.ts != nil }
    precondition(d.syntax.ts != nil, "first parse")
    func caps(_ t: TSDoc, _ s: NSString) -> String { t.highlight(NSRange(location: 0, length: s.length)).map { "\($0.0.location),\($0.0.length),\($0.1)" }.joined(separator: ";") }
    func replaceAllNow() -> Int {
        var n = -1
        area.replaceAll { n = $0 }
        spin(10) { n >= 0 }
        return n
    }
    let shadow = LSPShadow(d.ns.copy() as! NSString, version: 1)
    d.editHook = { r, delta, t in precondition(shadow.applyEdit(edited: r, delta: delta, text: t) != nil, "shadow refused \(r) \(delta)") }
    func inSync(_ what: String) { precondition(shadow.text as String == d.ns as String, "LSP shadow == text after \(what)") }
    area.finder(12)
    precondition(!area.findBar.isHidden && area.findBar.showsReplace && area.findHeight.constant == Style.findH * 2, "tag 12 opens find with the replace row")
    // one at a time: replace the selected match, the next one gets selected
    area.findBar.set(query: "foo")
    area.findBar.setReplacement("bar")
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    area.replaceCurrent()
    precondition(d.ns.substring(with: tv.selectedRange()) == "foo" && tv.selectedRange().location == (d.ns as String as NSString).range(of: "foo").location, "first Replace only selects the first match")
    area.replaceCurrent()
    precondition((d.ns as String).hasSuffix("// bar foo\n") && d.ns.substring(with: tv.selectedRange()) == "foo", "Replace swaps the selected match, selects the next: \((d.ns as String).debugDescription)")
    inSync("replace one")
    // regex with groups, all at once
    area.findBar.set(query: #"func (\w+)\(\) int"#)
    area.findBar.setReplacement("func $1(x int) int")
    // (regex mode is a toggle button: set through the options the bar reports)
    area.findBar.setRegex(true)
    let before = d.ns as String
    let n = replaceAllNow()
    precondition(n == 2 && (d.ns as String) == before.replacingOccurrences(of: "() int", with: "(x int) int"), "regex replace all with $1: \((d.ns as String).debugDescription)")
    inSync("replace all")
    let now = d.ns.copy() as! NSString
    precondition(caps(d.syntax.ts!, now) == caps(TSDoc(.go, text: now), now), "tree-sitter follows the replace")
    // an edit while the replacement is being built: nothing is replaced, the user is told
    area.findBar.set(query: "foo"); area.findBar.setReplacement("Q")
    var told = ""
    alertSink = { told = $0 }
    var got = -1
    area.replaceAll { got = $0 }
    tv.insertText("!", replacementRange: NSRange(location: 0, length: 0)) // same run loop turn, before the answer lands
    spin(10) { got >= 0 }
    alertSink = nil
    precondition(got == 0 && told.contains("changed while Replace All") && (d.ns as String).contains("foo") && !(d.ns as String).contains("Q"), "stale replace aborts: \(told)")
    inSync("aborted replace")
    // ^ is a line start, also when the search starts mid-text: Replace twice reaches line 2, Replace All agrees
    area.open(make("anchor.txt", "aab\naab\n"))
    let ad = area.current!
    area.findBar.setRegex(true)
    area.findBar.set(query: "^a"); area.findBar.setReplacement("X")
    ad.textView.setSelectedRange(NSRange(location: 0, length: 0))
    area.replaceCurrent(); area.replaceCurrent() // first selects, second replaces
    area.replaceCurrent(); area.replaceCurrent()
    precondition(ad.ns as String == "Xab\nXab\n", "one at a time with an anchor: \((ad.ns as String).debugDescription)")
    area.open(make("anchor2.txt", "aab\naab\n"))
    let ad2 = area.current!
    area.replaceAll { _ in }
    spin(10) { (ad2.ns as String) != "aab\naab\n" }
    precondition(ad2.ns as String == "Xab\nXab\n", "replace all with an anchor: \((ad2.ns as String).debugDescription)")
    // zero-length matches: Replace All puts text at each line start, Replace does it one at a time
    area.open(make("empty.txt", "a\nb"))
    let ed = area.current!
    area.findBar.set(query: "^"); area.findBar.setReplacement("> ")
    area.replaceAll { _ in }
    spin(10) { (ed.ns as String) != "a\nb" }
    precondition(ed.ns as String == "> a\n> b", "replace all with ^: \((ed.ns as String).debugDescription)")
    area.open(make("empty2.txt", "a\nb"))
    let ed2 = area.current!
    area.findBar.set(query: "$"); area.findBar.setReplacement(";")
    ed2.textView.setSelectedRange(NSRange(location: 0, length: 0))
    area.replaceCurrent()
    precondition(ed2.ns as String == "a\nb" && ed2.textView.selectedRange() == NSRange(location: 1, length: 0), "first Replace only selects the empty match")
    area.replaceCurrent(); area.replaceCurrent()
    precondition(ed2.ns as String == "a;\nb;", "one at a time with $, no double insert: \((ed2.ns as String).debugDescription)")
    area.findBar.setRegex(false)
    area.closeFind()
    area.showFind()
    precondition(!area.findBar.showsReplace && area.findHeight.constant == Style.findH, "plain Cmd-F reopens without the replace row")
    area.show(d)
    // a literal "$1" stays literal when regex is off
    area.findBar.setRegex(false)
    area.findBar.set(query: "bar")
    area.findBar.setReplacement("$1")
    spin(0.05) { false } // close the undo group of the edits before
    _ = replaceAllNow()
    spin(0.05) { false }
    precondition((d.ns as String).hasSuffix("// $1 foo\n"), "no regex: the replacement is plain text")
    inSync("literal replace")
    // undo: put back as the reverse edit (a headless text view registers no undo); redo through the same path
    precondition(d.undo.canUndo, "replace all registered undo")
    d.undo.undo()
    precondition((d.ns as String).hasSuffix("// bar foo\n") && d.undo.canUndo, "ONE undo step undoes the whole replace all: \((d.ns as String).debugDescription)")
    inSync("undo")
    // off for read-only and large docs
    var bad = Data("a foo b\n".utf8); bad.append(0xFF)
    try? bad.write(to: dir.appendingPathComponent("bad.bin"))
    alertSink = { _ in }
    area.open(dir.appendingPathComponent("bad.bin"))
    alertSink = nil
    area.findBar.set(query: "foo"); area.findBar.setReplacement("z")
    precondition(area.current!.readOnlyReason != nil && !area.canReplace && replaceAllNow() == 0 && (area.current!.ns as String).contains("foo"), "read-only: replace is off")
}
