import AppKit

/// What the status bar items do: go to line, line endings, indentation, language. Each rewrite is one undo step.
func statusActionsSelfTest() {
    let wasActive = Bench.active, wasTab = UserDefaults.standard.object(forKey: "tabSize")
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-actions-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer {
        Bench.active = wasActive
        if let wasTab { UserDefaults.standard.set(wasTab, forKey: "tabSize") } else { UserDefaults.standard.removeObject(forKey: "tabSize") }
        try? FileManager.default.removeItem(at: dir)
    }
    Prefs.tabSize = 4
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    let src = "package x\n\nfunc a() {\n\tx := 1\n\t_ = x\n}\n"
    let u = dir.appendingPathComponent("a.go")
    try? src.write(to: u, atomically: true, encoding: .utf8)
    area.open(u)
    let d = area.current!
    spin(10) { d.syntax.ts != nil }

    precondition(parseLineCol("42:7")! == (42, 7) && parseLineCol(" 3 ")! == (3, 1) && parseLineCol("x") == nil && parseLineCol("0") == nil, "line:col parsing")
    area.goTo(line: 4, column: 5) // just past the tab
    precondition(area.statusInfo().position == "Ln 4, Col 5" && d.ns.character(at: d.textView.selectedRange().location) == 120, "go to line 4 col 5: \(area.statusInfo().position)")
    area.goTo(line: 99, column: 99)
    precondition(area.statusInfo().line == 7, "past the end clamps to the last line: \(area.statusInfo().position)")

    // line endings: one edit, status follows, undo puts LF back
    spin(0.05) { false }
    area.setLineEndings(d, crlf: true)
    precondition(d.crlf && d.ns as String == src.replacingOccurrences(of: "\n", with: "\r\n") && area.statusInfo().eol == "CRLF", "to CRLF: \((d.ns as String).debugDescription)")
    spin(0.05) { false }
    d.undo.undo()
    precondition(!d.crlf && d.ns as String == src, "undo CRLF: \((d.ns as String).debugDescription)")
    precondition(area.eolMenu().items.map(\.state) == [.on, .off], "eol menu checks LF")

    // indentation: convert tabs to spaces, the override survives a settings change, undo restores both
    area.convertIndentation(d, toTabs: false)
    precondition(d.ns as String == src.replacingOccurrences(of: "\t", with: "    ") && !d.usesTabs && area.statusInfo().indent == "Spaces: 4", "to spaces: \((d.ns as String).debugDescription) \(area.statusInfo().indent)")
    area.applyFont() // settings changed: detection must not win over the user's pick
    precondition(!d.usesTabs, "override kept after applyFont")
    spin(0.05) { false }
    d.undo.undo()
    precondition(d.ns as String == src && d.indentOverride == nil && d.usesTabs, "undo indent convert: text \((d.ns as String) == src) override \(String(describing: d.indentOverride)) tabs \(d.usesTabs) \((d.ns as String).debugDescription)")
    d.undo.redo()
    precondition(d.ns as String == src.replacingOccurrences(of: "\t", with: "    ") && !d.usesTabs && d.indentOverride != nil, "redo indent convert")
    spin(0.05) { false }
    d.undo.undo()
    precondition(d.ns as String == src && d.usesTabs, "undo again")
    area.setIndent(d, tabs: false, step: 2)
    precondition(area.statusInfo().indent == "Spaces: 2" && area.indentMenu().items.first { $0.state == .on }?.title == "Indent Using 2 Spaces", "pick 2 spaces")
    area.setIndent(d, tabs: nil)
    precondition(area.statusInfo().indent == "Tab Size: 4", "detect again")

    // language: plain text drops the grammar, auto detect brings Go back
    area.setLanguage(d, nil)
    precondition(d.lang == nil && d.syntax.ts == nil && area.statusInfo().lang == "Plain Text", "plain text")
    area.setLanguage(d, Lang(d.url))
    spin(10) { d.syntax.ts != nil }
    precondition(d.lang == .go && d.syntax.ts != nil && area.statusInfo().lang == "Go", "back to Go, parsed")
    let sub = area.lspMenu().items.first { $0.title == "Change Language" }?.submenu
    precondition(sub?.items.first?.title == "Auto Detect (Go)" && sub?.items.first { $0.state == .on }?.title == "Go", "language submenu")
    print("status actions selftest ok")
}

/// Finder/Dock opens and window drops: folders become the project, files open as tabs, dropped files are not pasted as text.
func replaceInFilesSelfTest() {
    let wasActive = Bench.active
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-rif-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; try? FileManager.default.removeItem(at: dir) }
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    let a = dir.appendingPathComponent("a.go"), b = dir.appendingPathComponent("b.txt"), bad = dir.appendingPathComponent("bad.txt")
    try? "Foo foo FOO fooo\n".write(to: a, atomically: true, encoding: .utf8)
    try? "foo\n".write(to: b, atomically: true, encoding: .utf8)
    try? Data([0x66, 0x6f, 0x6f, 0xff]).write(to: bad) // not UTF-8: opens read-only
    area.open(b)
    let db = area.current!
    spin(5) { db.loaded }
    db.textView.insertText("foo ", replacementRange: NSRange(location: 0, length: 0)) // unsaved edit: replaced in the editor's text, not the disk's

    var result: (Int, [String])?
    area.replaceInFiles("foo", with: "bar", in: [a, b, bad]) { result = ($0, $1) }
    spin(10) { result != nil }
    let da = area.docs.first { $0.url.lastPathComponent == "a.go" }
    precondition(result?.0 == 6 && result?.1 == ["bad.txt"], "lower-case query ignores case; read-only skipped: \(String(describing: result))")
    precondition(da?.textView.string == "bar bar bar baro\n" && db.textView.string == "bar bar\n", "replaced: \(da?.textView.string ?? "-") / \(db.textView.string)")
    precondition(da?.dirty == true && (try? String(contentsOf: a, encoding: .utf8)) == "Foo foo FOO fooo\n", "left unsaved for review")
    precondition(area.current === db, "other files open in the background")
    da!.undo.undo()
    precondition(da?.textView.string == "Foo foo FOO fooo\n", "one undo step per file")
    result = nil
    area.replaceInFiles("Foo", with: "X", in: [a]) { result = ($0, $1) }
    spin(10) { result != nil }
    precondition(result?.0 == 1 && da?.textView.string == "X foo FOO fooo\n", "a capital letter matches case")
}

func openSelfTest() {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lide-open-\(getpid())").standardizedFileURL
    let proj = tmp.appendingPathComponent("proj"), other = tmp.appendingPathComponent("other")
    try? FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let a = proj.appendingPathComponent("a.go"), b = other.appendingPathComponent("b.txt"), c = other.appendingPathComponent("c.txt")
    for f in [a, b, c] { try? "x\n".write(to: f, atomically: true, encoding: .utf8) }
    let lastRoot = UserDefaults.standard.string(forKey: "lastRoot") // openRoot saves it: keep the user's
    defer {
        if let lastRoot { UserDefaults.standard.set(lastRoot, forKey: "lastRoot") } else { UserDefaults.standard.removeObject(forKey: "lastRoot") }
        try? FileManager.default.removeItem(at: tmp)
    }
    let d = AppDelegate()
    d.headless = true
    d.application(NSApp, open: [a]) // before the window: kept for didFinishLaunching
    precondition(d.window == nil, "an early open does not build the window")
    d.buildWindow()
    func names() -> [String] { d.editor.docs.map { $0.url.lastPathComponent } }
    d.open([a])
    precondition(d.search.root?.path == proj.path && names() == ["a.go"], "a file with no project: its folder becomes the project")
    d.open([b])
    precondition(d.search.root?.path == proj.path && names() == ["a.go", "b.txt"], "a file outside the project opens as a tab, project kept")
    d.open([other])
    precondition(d.search.root?.path == other.path && names() == ["a.go", "b.txt"], "a folder becomes the project, tabs kept")
    d.open([b])
    precondition(names() == ["a.go", "b.txt"] && d.editor.current?.url.lastPathComponent == "b.txt", "an open file is shown, not opened twice")

    let pb = NSPasteboard(name: NSPasteboard.Name("lide-open-test-\(getpid())"))
    defer { pb.releaseGlobally() }
    pb.clearContents()
    pb.writeObjects([c as NSURL])
    precondition(RootView.fileURLs(pb).map(\.path) == [c.path], "file URLs read from a drop")
    let tv = d.editor.current!.textView
    let before = tv.string
    let drop = FakeDrop(pb)
    precondition(tv.draggingEntered(drop) == .copy, "the text view takes file drags as opens")
    precondition(tv.performDragOperation(drop), "file drop on the text accepted")
    RunLoop.main.run(until: Date() + 0.1) // the open runs after the drop returns
    precondition(names() == ["a.go", "b.txt", "c.txt"] && tv.string == before, "dropped file opens as a tab, its path is not typed into the text: \(names())")
    pb.clearContents()
    pb.setString("hi", forType: .string)
    precondition(RootView.fileURLs(pb).isEmpty && d.rootView.draggingEntered(FakeDrop(pb)) == [], "text drags are not file opens")
}

private final class FakeDrop: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(_ pb: NSPasteboard) { draggingPasteboard = pb }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
