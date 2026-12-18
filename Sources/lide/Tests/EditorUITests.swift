import AppKit

// MARK: self-test

func editorUISelfTest() {
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    // diagnostic marks are temporary attributes and move with edits
    let doc = Doc(url: URL(fileURLWithPath: "/tmp/ui.go"), text: "package x\n\nvar a = 1\nvar b = 2\n")
    let target = doc.ns.range(of: "b")
    doc.textView.layoutManager!.addTemporaryAttribute(.lideDiag, value: DiagMark(1, "m"), forCharacterRange: target)
    doc.textView.textStorage!.replaceCharacters(in: NSRange(location: 0, length: 0), with: "// c\n")
    precondition(doc.diagMark(at: target.location + 5)?.message == "m" && doc.diagMark(at: target.location) == nil, "squiggle follows an edit above it")
    precondition(doc.diagLines(in: NSRange(location: 0, length: doc.ns.length)) == [4: 1], "gutter line of the mark: \(doc.diagLines(in: NSRange(location: 0, length: doc.ns.length)))")
    doc.textView.layoutManager!.addTemporaryAttribute(.lideDiag, value: DiagMark(2, "w"), forCharacterRange: NSRange(location: target.location + 5 - 4, length: 1))
    precondition(doc.diagMarks(in: NSRange(location: 0, length: doc.ns.length))[4]?.message == "m", "the error wins the line's message over a warning")
    // completion while typing: a word letter yes; Cmd/Ctrl keys, a number, a non-letter no
    let ty = Doc(url: URL(fileURLWithPath: "/tmp/t.go"), text: "fo 12 x.")
    precondition(EditorArea.typingCompletes("o", [], ty, caret: 2) && EditorArea.typingCompletes("o", .shift, ty, caret: 2), "letter")
    precondition(!EditorArea.typingCompletes("v", .command, ty, caret: 2) && !EditorArea.typingCompletes("o", .control, ty, caret: 2), "key equivalents")
    // Cmd-hover link: the whole word under the pointer, only when a language server can answer
    precondition(ty.linkWord(at: 1) == nil, "no server, no link")
    let linkClient = LSPClient(exe: "/usr/bin/true", args: [], root: URL(fileURLWithPath: "/tmp"), path: []) // never started
    ty.lsp = linkClient
    precondition(ty.linkWord(at: 1) == NSRange(location: 0, length: 2) && ty.linkWord(at: 2) == nil, "word under the pointer; a space is no link")
    ty.lsp = nil
    precondition(!EditorArea.typingCompletes("2", [], ty, caret: 5) && !EditorArea.typingCompletes(".", [], ty, caret: 8) && !EditorArea.typingCompletes(" ", [], ty, caret: 3), "number, dot, space")
    // LSP positions: UTF-16 columns, clamped to the line
    let u16 = Doc(url: URL(fileURLWithPath: "/tmp/u.go"), text: "a\u{1F600}b\nxyz")
    precondition(u16.nsRange(LSPRange(start: LSPPosition(line: 0, col: 1), end: LSPPosition(line: 0, col: 3))) == NSRange(location: 1, length: 2), "emoji is two columns")
    precondition(u16.offset(line: 0, col: 99) == 4 && u16.offset(line: 9, col: 1) == 6 && u16.offset(line: 1, col: 2) == 7, "clamped positions")
    // find options
    let text = "Foo foo food\nfoo" as NSString
    func count(_ q: String, case c: Bool = false, word: Bool = false, re: Bool = false) -> Int? {
        FindEngine.matches(text, FindOptions(query: q, matchCase: c, wholeWord: word, regex: re))?.count
    }
    precondition(count("foo") == 4 && count("foo", case: true) == 3 && count("foo", word: true) == 3 && count("fo+d", re: true) == 1, "find options")
    precondition(count("(", re: true) == nil && count("") == nil && count("a.c") == 0, "bad regex, empty query, literal dot")
    // completion list
    func item(_ l: String) -> LSPCompletionItem { LSPCompletionItem(label: l, kind: 3, detail: nil, insertText: l, edit: nil, sortText: l) }
    precondition(completionFilter([item("Print"), item("fmt"), item("sprint")], prefix: "pri").map(\.label) == ["Print", "sprint"], "starts-with first")
    precondition(stripSnippet("foo(${1:a}, ${2:b})$0") == "foo(a, b)" && stripSnippet("plain") == "plain", "snippets")
    // the editor area: keys, find routing, status, tabs
    Bench.active = true
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-ui-\(getpid()).txt")
    try? "foo bar foo\n".write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }
    let area = EditorArea()
    var status: StatusInfo?
    area.onStatus = { status = $0 }
    area.open(url)
    let d = area.current!, tv = d.textView
    precondition(area.tabBar.tabs.count == 1 && area.tabBar.active == 0 && area.tabBar.tabs[0].title == url.lastPathComponent, "tab shown")
    tv.setSelectedRange(NSRange(location: 6, length: 0))
    precondition(status?.line == 1 && status?.col == 7 && status?.lang == "Plain Text", "status on selection: \(String(describing: status))")
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }
    for k: UInt16 in [48, 36, 125, 126, 53] { precondition(!area.handleKey(key(k), d), "key \(k) passes through while completion is closed") }
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    area.ui.items = [item("alpha"), item("alps"), item("beta")]
    area.ui.wordStart = 0
    area.refilterCompletion(d)
    precondition(area.ui.list != nil && area.ui.shown.count == 3, "list open")
    precondition(area.handleKey(key(125), d) && area.ui.list!.selected == 1 && area.handleKey(key(126), d) && area.ui.list!.selected == 0, "up/down move")
    precondition(area.handleKey(key(53), d) && area.ui.list == nil, "Esc closes the list")
    area.ui.items = [item("alpha"), item("alps")]
    area.refilterCompletion(d)
    precondition(area.handleKey(key(48), d) && area.ui.list == nil && d.ns.hasPrefix("alphafoo bar"), "Tab accepts: \(d.ns)")
    precondition(area.handleKey(key(49, .control), d) && area.handleKey(key(111), d), "Ctrl-Space and F12 are ours (no server: nothing happens)")
    let menu = NSMenuItem(title: "Find", action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: "")
    precondition((tv as! EditorTextView).validateUserInterfaceItem(menu), "Cmd-F menu items stay enabled")
    menu.tag = 1
    tv.performTextFinderAction(menu)
    precondition(!area.findBar.isHidden, "tag 1 shows the find bar")
    area.findBar.set(query: "foo")
    area.runFind()
    spin(5) { area.ui.matches.count == 2 }
    precondition(area.ui.matches.count == 2, "two matches")
    func press(_ tag: Int) { menu.tag = tag; tv.performTextFinderAction(menu) }
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    press(2); precondition(tv.selectedRange() == area.ui.matches[0], "next -> first")
    press(2); precondition(tv.selectedRange() == area.ui.matches[1], "next -> second")
    press(2); precondition(tv.selectedRange() == area.ui.matches[0], "next wraps")
    press(3); precondition(tv.selectedRange() == area.ui.matches[1], "previous wraps")
    precondition(area.handleKey(key(53), d) && area.findBar.isHidden, "Esc closes the find bar")
    // indent guides follow the appearance
    tv.appearance = NSAppearance(named: .aqua)
    precondition((tv as! EditorTextView).guideColor.usingColorSpace(.genericGray)!.whiteComponent < 0.5, "guides are dark on a light editor")
    tv.appearance = NSAppearance(named: .darkAqua)
    precondition((tv as! EditorTextView).guideColor.usingColorSpace(.genericGray)!.whiteComponent > 0.5, "guides are light on a dark editor")
    diskSelfTest()
    reviewSelfTest()
    replaceSelfTest()
    indentBlockSelfTest()
    statusBarSelfTest()
    statusActionsSelfTest()
    openSelfTest()
    editCommandsSelfTest()
    sessionSelfTest()
    homeSelfTest()
    treeActionsSelfTest()
    minimapSelfTest()
    fixOnSaveSelfTest()
    settingsSelfTest()
    serversSelfTest()
    lspFeaturesSelfTest()
    featuresSelfTest()
    selectionSelfTest()
    replaceInFilesSelfTest()
    scrollSelfTest()
    viewerSelfTest()
    trustStatusSelfTest()
    print("editor ui selftest ok")
}

/// Open and save safety (MED-2, MED-3, save checks) and the hover text renderer.
func diskSelfTest() {
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    // hover: no fences, no backticks, code in mono, a divider attachment
    let md = "```go\nfunc f() int\n```\n---\nUse `f` for **speed**"
    let hv = HoverPopover.render(md, Style.oneDark, dividerWidth: 50)
    let hs = hv.string
    precondition(!hs.contains("`") && !hs.contains("**") && hs.hasPrefix("func f() int\n") && hs.hasSuffix("Use f for speed"), "hover text: \(hs.debugDescription)")
    precondition((hv.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.isFixedPitch == true, "code line is mono")
    precondition((hv.attribute(.font, at: hs.count - 1, effectiveRange: nil) as? NSFont)?.isFixedPitch == false, "prose is not mono")
    var att = false
    hv.enumerateAttribute(.attachment, in: NSRange(location: 0, length: hv.length)) { v, _, _ in if v != nil { att = true } }
    precondition(att, "--- becomes a divider")
    precondition(HoverPopover.render("plain text", Style.oneDark, dividerWidth: 5).string == "plain text", "plain stays plain")

    var alerts: [String] = []
    alertSink = { alerts.append($0) }
    let saveMax = Doc.maxFile
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-disk-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { alertSink = nil; DiskWrite.confirmHook = nil; Doc.maxFile = saveMax; try? FileManager.default.removeItem(at: dir) }
    let area = EditorArea()
    func file(_ name: String, _ s: String, mode: mode_t = 0o644) -> URL {
        let u = dir.appendingPathComponent(name)
        try? s.write(to: u, atomically: true, encoding: .utf8)
        chmod(u.path, mode)
        return u
    }
    func read(_ u: URL) -> String { (try? String(contentsOf: u, encoding: .utf8)) ?? "" }

    // MED-2: folders, pipes and over-size files are refused; nothing hangs
    area.open(dir)
    precondition(area.docs.isEmpty && alerts.last?.contains("not a regular file") == true, "folder refused: \(alerts)")
    let fifo = dir.appendingPathComponent("pipe")
    precondition(mkfifo(fifo.path, 0o600) == 0)
    area.open(fifo)
    precondition(area.docs.isEmpty && alerts.last?.contains("not a regular file") == true, "pipe refused without hanging")
    Doc.maxFile = 1 << 20
    area.open(file("big.txt", String(repeating: "x", count: 3 << 20)))
    precondition(area.docs.isEmpty && alerts.last?.contains("lide opens files up to") == true, "over the cap refused")
    Doc.maxFile = saveMax
    // MED-2: a file that grows past the cap while loading stops at the cap, read-only
    let grown = file("grown.txt", String(repeating: "line of text\n", count: 250_000))
    func streamed(_ u: URL, closeFirst: Bool) -> Doc {
        let fd = Darwin.open(u.path, O_RDONLY)
        let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let head = (try? fh.read(upToCount: Doc.firstChunk)) ?? Data()
        let end = Doc.cutEnd(head)
        let d = Doc(url: u, text: Doc.decode(Data(head.prefix(end))).text as String)
        if closeFirst { Darwin.close(fd) }
        d.stream(fh, carry: Data(head.suffix(from: head.startIndex + end)), readSoFar: head.count) { if !closeFirst { Darwin.close(fd) } }
        spin(20) { d.loaded }
        precondition(d.loaded, "stream finished")
        return d
    }
    Doc.maxFile = 1 << 20
    let capped = streamed(grown, closeFirst: false)
    Doc.maxFile = saveMax
    precondition(capped.readOnlyReason?.contains("larger than") == true && !capped.textView.isEditable && capped.ns.length <= (1 << 20), "stops at the cap: \(capped.ns.length) \(capped.readOnlyReason ?? "")")
    // MED-3: a read error ends the load read-only, never as an editable partial file
    let broken = streamed(grown, closeFirst: true)
    precondition(broken.readOnlyReason?.contains("read error") == true && !broken.textView.isEditable, "read error -> read-only")

    // save: through a symlink, keeping permission bits
    let real = file("real.txt", "hello\n", mode: 0o600)
    let link = dir.appendingPathComponent("link.txt")
    try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    area.open(link)
    let d = area.current!
    precondition(area.docs.count == 1 && d.ns as String == "hello\n" && d.onDisk != nil, "opened through the link")
    d.textView.insertText("A", replacementRange: NSRange(location: 0, length: 0))
    area.saveCurrent()
    var st = stat()
    precondition(lstat(link.path, &st) == 0 && st.st_mode & S_IFMT == S_IFLNK, "the symlink is still a symlink")
    precondition(read(real) == "Ahello\n" && stat(real.path, &st) == 0 && st.st_mode & 0o777 == 0o600, "saved through the link, mode 0600 kept")
    precondition(!d.dirty, "clean after save")
    // save: a file that changed on disk is never overwritten silently
    try? "other\n".write(to: real, atomically: true, encoding: .utf8)
    var tv = timeval(tv_sec: Int(Date().timeIntervalSince1970) + 30, tv_usec: 0)
    var tvs = [tv, tv]
    utimes(real.path, &tvs)
    tv.tv_sec += 1
    d.textView.insertText("B", replacementRange: NSRange(location: 0, length: 0))
    alerts = []
    area.saveCurrent()
    precondition(read(real) == "other\n" && d.dirty && alerts.last?.contains("changed on disk") == true, "refused, asked (alertSink path): \(alerts)")
    DiskWrite.confirmHook = { _ in false }
    area.saveCurrent()
    precondition(read(real) == "other\n" && d.dirty, "Cancel keeps the other file")
    DiskWrite.confirmHook = { _ in true }
    area.saveCurrent()
    precondition(read(real).hasPrefix("BA") && !d.dirty, "Overwrite writes")
    DiskWrite.confirmHook = nil
    // chmod after open (mtime unchanged): no "changed on disk" question, and the new mode is what survives the save
    let chm = file("chm.sh", "echo\n", mode: 0o644)
    area.open(chm)
    area.current!.textView.insertText("#", replacementRange: NSRange(location: 0, length: 0))
    chmod(chm.path, 0o755)
    alerts = []
    area.saveCurrent()
    precondition(alerts.isEmpty && read(chm) == "#echo\n" && stat(chm.path, &st) == 0 && st.st_mode & 0o777 == 0o755, "chmod after open is kept, no stale question: \(alerts) \(String(st.st_mode & 0o777, radix: 8))")
    // a plain 0755 file keeps its bits too, and an unchanged disk saves without asking
    let script = file("run.sh", "echo\n", mode: 0o755)
    area.open(script)
    area.current!.textView.insertText("#", replacementRange: NSRange(location: 0, length: 0))
    alerts = []
    area.saveCurrent()
    precondition(alerts.isEmpty && read(script) == "#echo\n" && stat(script.path, &st) == 0 && st.st_mode & 0o777 == 0o755, "0755 kept, no question: \(alerts)")
}

/// Restricted status for the active doc, and trustWorkspace (with its refusal), on a temp root.
func trustStatusSelfTest() {
    let hub = LSPHub.shared, defaults = UserDefaults.standard, key = "lide.trustedRoots"
    let savedTrust = defaults.object(forKey: key), savedRoot = hub.root
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-trust-\(getpid())").resolvingSymlinksInPath()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer {
        hub.root = savedRoot; try? FileManager.default.removeItem(at: dir)
        if let s = savedTrust { defaults.set(s, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
    let src = dir.appendingPathComponent("a.go")
    try? "package main\n".write(to: src, atomically: true, encoding: .utf8)
    hub.root = dir
    let area = EditorArea()
    var last: StatusInfo?
    area.onStatus = { last = $0 }
    area.open(src)
    precondition(area.statusInfo().lsp == "Restricted", "untrusted folder: Restricted, got \(area.statusInfo().lsp)")
    precondition(LSPHub.trust(dir), "trust the temp root")
    precondition(last != nil && last?.lsp != "Restricted" && area.statusInfo().lsp != "Restricted", "trusted: status leaves Restricted")
}
