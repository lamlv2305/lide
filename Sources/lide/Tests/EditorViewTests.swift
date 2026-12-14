import AppKit

/// The text must start right of the gutter whenever a doc is shown: the clip's origin is -inset (not 0, which hides the first column under the line numbers).
func scrollSelfTest() {
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    let wasActive = Bench.active
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-scroll-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; try? FileManager.default.removeItem(at: dir) }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    func make(_ name: String, _ s: String) -> URL { let u = dir.appendingPathComponent(name); try? s.write(to: u, atomically: true, encoding: .utf8); return u }
    func atGutter(_ d: Doc, _ when: String) {
        let clip = d.scroll.contentView
        precondition(clip.contentInsets.left > 0 && clip.bounds.origin.x == -clip.contentInsets.left, "text starts right of the gutter \(when): clip x \(clip.bounds.origin.x), inset \(clip.contentInsets.left)")
    }
    // like the real app: the first file opens (from the command line) before the window has been laid out
    let small = make("s.go", "package x\n\nfunc a() {}\n")
    area.open(small)
    var d = area.current!
    win.contentView = area.view
    win.contentView?.layoutSubtreeIfNeeded()
    atGutter(d, "after layout")
    spin(0.3) { false }
    atGutter(d, "after a moment")
    var big = ""
    for i in 0..<60000 { big += "line \(i) of the file\n" } // more than a first chunk: streams in, the gutter grows
    area.open(make("b.txt", big))
    d = area.current!
    atGutter(d, "streaming doc, right after open")
    spin(20) { d.loaded }
    atGutter(d, "after the load")
    area.select(line: 50000, col: 0, len: 4)
    spin(1) { false }
    atGutter(d, "after a jump")
    area.show(area.docs[0])
    atGutter(area.docs[0], "after a tab switch")
    area.show(d)
    atGutter(d, "after switching back")
}

/// Tab / Shift-Tab on a column selection or whole lines, through the editor (LSP feed, tree-sitter), and word wrap.
func indentBlockSelfTest() {
    // plain text view, four-space unit
    let bt = NSTextView()
    let ind = "    "
    bt.string = "a => 1\nbb => 2\nc\n"
    let col = { (a: Int, b: Int, c: Int) in [NSRange(location: a, length: 2), NSRange(location: b, length: 2), NSRange(location: c, length: 0)].map { NSValue(range: $0) } }
    bt.selectedRanges = col(2, 10, 15)
    precondition(indentBlock(bt, unit: ind, out: false) && bt.string == "a \(ind)=> 1\nbb \(ind)=> 2\nc\n", "block indent: \(bt.string)")
    precondition(bt.selectedRanges.map(\.rangeValue) == [NSRange(location: 2 + ind.count, length: 2), NSRange(location: 10 + 2 * ind.count, length: 2)], "block keeps selection")
    _ = indentBlock(bt, unit: ind, out: true)
    precondition(bt.string == "a => 1\nbb => 2\nc\n", "block outdent: \(bt.string)")
    bt.selectedRanges = [NSValue(range: NSRange(location: 0, length: 3))]
    precondition(!indentBlock(bt, unit: ind, out: false), "one-line selection: normal Tab")
    bt.string = "a\n\n  b\nc\n"
    bt.setSelectedRange(NSRange(location: 0, length: 6)) // "a" through "  b", empty line between
    precondition(indentBlock(bt, unit: ind, out: false) && bt.string == "\(ind)a\n\n\(ind)  b\nc\n", "line indent: \(bt.string)")
    precondition(bt.selectedRange() == NSRange(location: 0, length: 6 + 2 * ind.count), "line indent keeps lines selected: \(bt.selectedRange())")
    _ = indentBlock(bt, unit: ind, out: true)
    precondition(bt.string == "a\n\n  b\nc\n" && bt.selectedRange() == NSRange(location: 0, length: 6), "line outdent: \(bt.string) \(bt.selectedRange())")
    bt.string = "x\n\tfoo\n"
    bt.setSelectedRange(NSRange(location: 4, length: 0)) // caret inside "\tfoo"
    precondition(indentBlock(bt, unit: ind, out: true) && bt.string == "x\nfoo\n" && bt.selectedRange().location == 3, "caret outdent: \(bt.string)")

    // through the editor: a Go file (tabs) gets tabs, LSP shadow and tree-sitter follow the multi-line edit
    let wasActive = Bench.active, wasWrap = Prefs.wordWrap
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-indent-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; Prefs.wordWrap = wasWrap; try? FileManager.default.removeItem(at: dir) }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    win.contentView?.layoutSubtreeIfNeeded()
    let u = dir.appendingPathComponent("i.go")
    try? "package x\n\nfunc a() {\n\tx := 1\n\t_ = x\n}\n".write(to: u, atomically: true, encoding: .utf8)
    area.open(u)
    let d = area.current!, tv = d.textView
    let end = Date(timeIntervalSinceNow: 10)
    while d.syntax.ts == nil && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    precondition(d.syntax.ts != nil && d.usesTabs, "go file parsed, indented with tabs")
    let shadow = LSPShadow(d.ns.copy() as! NSString, version: 1)
    d.editHook = { r, delta, t in precondition(shadow.applyEdit(edited: r, delta: delta, text: t) != nil, "shadow refused \(r) \(delta)") }
    let body = (d.ns as String as NSString).range(of: "\tx := 1\n\t_ = x\n")
    tv.setSelectedRange(body)
    precondition(area.textView(tv, doCommandBy: #selector(NSResponder.insertTab(_:))), "Tab on two lines is ours")
    precondition(d.ns as String == "package x\n\nfunc a() {\n\t\tx := 1\n\t\t_ = x\n}\n", "go block indent uses tabs: \((d.ns as String).debugDescription)")
    precondition(shadow.text as String == d.ns as String, "LSP shadow follows block indent")
    precondition(area.textView(tv, doCommandBy: #selector(NSResponder.insertBacktab(_:))), "Shift-Tab is ours")
    precondition(d.ns as String == "package x\n\nfunc a() {\n\tx := 1\n\t_ = x\n}\n" && shadow.text as String == d.ns as String, "block outdent back: \((d.ns as String).debugDescription)")
    let now = d.ns.copy() as! NSString
    let caps = { (t: TSDoc) in t.highlight(NSRange(location: 0, length: now.length)).map { "\($0.0.location),\($0.0.length),\($0.1)" }.joined(separator: ";") }
    precondition(caps(d.syntax.ts!) == caps(TSDoc(.go, text: now)), "tree-sitter follows block indent")

    // word wrap: the view fills the window, no sideways scroll, a long line takes several rows
    tv.insertText("// " + String(repeating: "word ", count: 200) + "\n", replacementRange: NSRange(location: d.ns.length, length: 0))
    Prefs.wordWrap = true
    area.applyFont()
    let fill = d.scroll.contentSize.width - d.scroll.contentView.contentInsets.left
    precondition(abs(tv.frame.width - fill) < 1 && !d.scroll.hasHorizontalScroller, "wrap: width \(tv.frame.width) fill \(fill)")
    let lm = tv.layoutManager!, longLine = (d.ns as String as NSString).range(of: "// word")
    var rows = 0, g = lm.glyphRange(forCharacterRange: (d.ns as NSString).lineRange(for: longLine), actualCharacterRange: nil)
    lm.enumerateLineFragments(forGlyphRange: g) { _, _, _, _, _ in rows += 1 }
    precondition(rows > 1, "long line wraps: \(rows) rows")
    let li = Doc.lineIndex(d.starts, longLine.location)
    let row1 = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: d.starts[li]), effectiveRange: nil)
    precondition(abs(d.lineHeight(li, first: row1) - CGFloat(rows) * row1.height) < 1, "bars and guides cover all \(rows) rows: \(d.lineHeight(li, first: row1))")
    Prefs.wordWrap = false
    area.applyFont()
    precondition(tv.frame.width > fill && d.scroll.hasHorizontalScroller, "no wrap: wide view again")
    g = lm.glyphRange(forCharacterRange: (d.ns as NSString).lineRange(for: longLine), actualCharacterRange: nil)
    rows = 0
    lm.enumerateLineFragments(forGlyphRange: g) { _, _, _, _, _ in rows += 1 }
    precondition(rows == 1, "no wrap: one row, got \(rows)")
    print("indent block selftest ok")
}

/// Status bar values like VS Code (indent, encoding, line endings, selection, Col with tabs) and what a narrow bar drops.
func statusBarSelfTest() {
    let wasActive = Bench.active
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-status-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; try? FileManager.default.removeItem(at: dir) }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    func open(_ name: String, _ data: Data) -> Doc { let u = dir.appendingPathComponent(name); try? data.write(to: u); area.open(u); return area.current! }

    let g = open("a.go", Data("package x\n\nfunc a() {\n\tx := 1\n}\n".utf8))
    g.textView.setSelectedRange(NSRange(location: (g.ns as String as NSString).range(of: "x :=").location, length: 0))
    var st = area.statusInfo()
    precondition(st.indent == "Tab Size: \(Prefs.tabSize)" && st.encoding == "UTF-8" && st.eol == "LF", "go file: \(st)")
    precondition(st.line == 4 && st.col == Prefs.tabSize + 1 && st.position == "Ln 4, Col \(Prefs.tabSize + 1)", "Col counts the tab's columns: \(st.position)")
    g.textView.setSelectedRange(NSRange(location: 0, length: 7))
    precondition(area.statusInfo().position == "Ln 1, Col 1 (7 selected)", "selection count: \(area.statusInfo().position)")
    g.textView.selectedRanges = [NSRange(location: 0, length: 1), NSRange(location: 11, length: 1)].map { NSValue(range: $0) }
    precondition(area.statusInfo().position.hasSuffix("(2 selections)"), "several selections: \(area.statusInfo().position)")

    let t = open("b.ts", Data([0xEF, 0xBB, 0xBF]) + Data("function f() {\r\n  return 1\r\n}\r\n".utf8))
    st = area.statusInfo()
    precondition(t.crlf && st.indent == "Spaces: 2" && st.encoding == "UTF-8 with BOM" && st.eol == "CRLF" && st.lang == "TypeScript", "ts file: \(st)")
    // Enter and paste keep the file's line endings: CRLF in, CRLF out; CRLF pasted into an LF file becomes LF
    let ret = (t.ns as String as NSString).range(of: "return 1")
    t.textView.setSelectedRange(NSRange(location: NSMaxRange(ret), length: 0))
    _ = area.textView(t.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    let pb = NSPasteboard(name: .init("lide-selftest-\(getpid())"))
    pb.clearContents(); pb.setString("a\nb", forType: .string)
    _ = t.textView.readSelection(from: pb, type: .string)
    let tt = t.ns as String
    precondition(tt == "function f() {\r\n  return 1\r\n  a\r\nb\r\n}\r\n", "CRLF kept: \(tt.debugDescription)")
    area.show(g)
    pb.clearContents(); pb.setString("// p\r\n// q\r\n", forType: .string)
    g.textView.setSelectedRange(NSRange(location: 0, length: 0))
    _ = g.textView.readSelection(from: pb, type: .string)
    precondition((g.ns as String).hasPrefix("// p\n// q\npackage") && !(g.ns as String).contains("\r"), "LF file gets LF: \((g.ns as String).prefix(20).debugDescription)")
    pb.releaseGlobally()

    // narrow bar: encoding, then line endings, then indent go first; position, language and LSP stay
    let bar = StatusBar(frame: NSRect(x: 0, y: 0, width: 1000, height: Style.statusH))
    bar.info = StatusInfo(errors: 1, warnings: 2, line: 10, col: 3, lang: "Go", lsp: "gopls", lspLook: .ready, indent: "Tab Size: 4", encoding: "UTF-8 with BOM", eol: "LF")
    precondition(bar.visibleTexts() == ["Ln 10, Col 3", "Tab Size: 4", "UTF-8 with BOM", "LF", "Go", "gopls"], "wide bar: \(bar.visibleTexts())")
    bar.frame.size.width = 330
    let narrow = bar.visibleTexts()
    precondition(!narrow.contains("UTF-8 with BOM") && narrow.contains("Ln 10, Col 3") && narrow.contains("Go") && narrow.contains("gopls"), "narrow bar: \(narrow)")
    bar.frame.size.width = 120
    precondition(bar.visibleTexts() == ["Ln 10, Col 3", "Go", "gopls"], "tiny bar keeps the essentials: \(bar.visibleTexts())")
    // the language/LSP menu without a server: says why, always offers the settings page
    _ = open("c.md", Data("# hi\n".utf8))
    precondition(area.lspMenu().items.map(\.title) == ["No language server for Markdown", "", "Change Language", "Language Servers…"], "md menu: \(area.lspMenu().items.map(\.title))")
    area.show(g)
    let gm = area.lspMenu().items.map(\.title)
    precondition(gm.first == "gopls: not started, this folder is not trusted" && gm.last == "Language Servers…", "untrusted go menu: \(gm)")
    var shown = false
    area.onShowServers = { shown = true }
    (area.lspMenu().items.last as? ActionItem).map { _ = $0.target?.perform($0.action, with: $0) }
    precondition(shown, "Language Servers… opens settings")
    precondition(shortVersion(#"{"GoVersion":"go1.23","Main":{"Path":"golang.org/x/tools/gopls","Version":"v0.22.0"}}"#) == "v0.22.0", "gopls build info")
    precondition(shortVersion("4.3.3") == "4.3.3" && shortVersion("0.3.2 (abc 2024-01-01)") == "0.3.2" && shortVersion("") == nil, "plain versions")
    // typescript-language-server: the global TypeScript next to the server, only when the project has none
    let tsTmp = dir.appendingPathComponent("tsfb"), fm = FileManager.default
    let gl = tsTmp.appendingPathComponent("g/lib/node_modules"), proj = tsTmp.appendingPathComponent("proj/sub")
    for p in ["typescript-language-server/lib", "typescript/lib"] { try? fm.createDirectory(at: gl.appendingPathComponent(p), withIntermediateDirectories: true) }
    try? fm.createDirectory(at: proj, withIntermediateDirectories: true)
    try? fm.createDirectory(at: tsTmp.appendingPathComponent("g/bin"), withIntermediateDirectories: true)
    fm.createFile(atPath: gl.appendingPathComponent("typescript-language-server/lib/cli.mjs").path, contents: Data())
    fm.createFile(atPath: gl.appendingPathComponent("typescript/lib/tsserver.js").path, contents: Data())
    let bin = tsTmp.appendingPathComponent("g/bin/typescript-language-server")
    try? fm.createSymbolicLink(at: bin, withDestinationURL: gl.appendingPathComponent("typescript-language-server/lib/cli.mjs"))
    let fb = LSPHub.tsserverFallback(exe: bin.path, root: proj)
    precondition(fb.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() } == gl.appendingPathComponent("typescript/lib/tsserver.js").resolvingSymlinksInPath(), "global fallback: \(fb ?? "nil")")
    let local = tsTmp.appendingPathComponent("proj/node_modules/typescript/lib")
    try? fm.createDirectory(at: local, withIntermediateDirectories: true)
    fm.createFile(atPath: local.appendingPathComponent("tsserver.js").path, contents: Data())
    precondition(LSPHub.tsserverFallback(exe: bin.path, root: proj) == nil, "a parent folder's own TypeScript wins")
    print("status bar selftest ok")
}
