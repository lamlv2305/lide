import AppKit

// MARK: self test

func editCommandsSelfTest() {
    let wasActive = Bench.active, wasPairs = UserDefaults.standard.object(forKey: "autoClosePairs")
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-editcmd-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer {
        Bench.active = wasActive
        if let wasPairs { UserDefaults.standard.set(wasPairs, forKey: "autoClosePairs") } else { UserDefaults.standard.removeObject(forKey: "autoClosePairs") }
        try? FileManager.default.removeItem(at: dir)
    }
    func spin(_ secs: Double) { RunLoop.main.run(until: Date() + secs) }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    func open(_ name: String, _ text: String) -> (Doc, EditorTextView) {
        let u = dir.appendingPathComponent(name)
        try? text.write(to: u, atomically: true, encoding: .utf8)
        area.open(u)
        return (area.current!, area.current!.textView as! EditorTextView)
    }
    func undo(_ d: Doc) { spin(0.02); d.undo.undo() } // a run loop turn closes the undo group
    let typed = NSRange(location: NSNotFound, length: 0)

    // toggle comment
    var (d, tv) = open("a.go", "func a() {\n\tx := 1\n\n\ty := 2\n}\n")
    tv.setSelectedRange(NSRange(location: 12, length: 14)) // "x := 1" through "y := 2"
    tv.toggleComment(nil)
    precondition(tv.string == "func a() {\n\t// x := 1\n\n\t// y := 2\n}\n", "comment at the common indent, blank line left alone: \(tv.string.debugDescription)")
    precondition((tv.string as NSString).substring(with: tv.selectedRange()).hasPrefix("// x"), "selection keeps covering the lines")
    spin(0.02) // each key press is its own undo step
    tv.toggleComment(nil)
    precondition(tv.string == "func a() {\n\tx := 1\n\n\ty := 2\n}\n", "toggle again uncomments")
    undo(d)
    precondition(tv.string == "func a() {\n\t// x := 1\n\n\t// y := 2\n}\n", "uncomment is one undo step")
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    tv.toggleComment(nil)
    precondition(tv.string.hasPrefix("// func a() {\n"), "caret line commented")
    precondition(LineEdit.toggleComment("//a\n// b\n", NSRange(location: 0, length: 9), marker: "//").map(\.0) == [NSRange(location: 0, length: 2), NSRange(location: 4, length: 3)], "uncomment drops one space after the marker")
    precondition(LineEdit.toggleComment("// a\nb\n", NSRange(location: 0, length: 7), marker: "//").count == 2, "mixed lines: comment all")
    (d, tv) = open("c.yaml", "a: 1\n")
    tv.toggleComment(nil)
    precondition(tv.string == "# a: 1\n", "yaml uses #")
    (d, tv) = open("r.md", "text\n")
    tv.toggleComment(nil)
    precondition(tv.string == "text\n", "no line comment in markdown: no change")

    // move and duplicate lines
    (d, tv) = open("m.go", "1\n2\n3")
    tv.setSelectedRange(NSRange(location: 4, length: 0))
    tv.moveLineUp(nil)
    precondition(tv.string == "1\n3\n2" && tv.selectedRange().location == 2, "last line (no line break) moves up: \(tv.string.debugDescription) \(tv.selectedRange())")
    tv.moveLineDown(nil)
    precondition(tv.string == "1\n2\n3" && tv.selectedRange().location == 4, "and back down")
    tv.moveLineDown(nil)
    precondition(tv.string == "1\n2\n3", "last line can't move down")
    tv.setSelectedRange(NSRange(location: 0, length: 4)) // lines 1-2, ends at the start of line 3
    spin(0.02)
    tv.moveLineDown(nil)
    precondition(tv.string == "3\n1\n2" && tv.selectedRange() == NSRange(location: 2, length: 3), "two lines move down together: \(tv.string.debugDescription) \(tv.selectedRange())")
    undo(d)
    precondition(tv.string == "1\n2\n3", "move is one undo step")
    tv.setSelectedRange(NSRange(location: 4, length: 0))
    tv.duplicateLineDown(nil)
    precondition(tv.string == "1\n2\n3\n3" && tv.selectedRange().location == 6, "duplicate the last line down")
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    tv.duplicateLineUp(nil)
    precondition(tv.string == "1\n1\n2\n3\n3" && tv.selectedRange().location == 0, "duplicate up keeps the caret on the top copy")
    (d, tv) = open("crlf.go", "1\r\n2\r\n3")
    tv.setSelectedRange(NSRange(location: 6, length: 0))
    tv.moveLineUp(nil)
    precondition(tv.string == "1\r\n3\r\n2", "CRLF kept when moving: \(tv.string.debugDescription)")
    tv.setSelectedRange(NSRange(location: 6, length: 0))
    tv.duplicateLineDown(nil)
    precondition(tv.string == "1\r\n3\r\n2\r\n2", "CRLF duplicate: \(tv.string.debugDescription)")

    // auto-closed pairs
    Prefs.autoClosePairs = true
    (d, tv) = open("p.go", "")
    tv.insertText("f(", replacementRange: typed) // two characters at once: plain insert
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    tv.insertText("", replacementRange: NSRange(location: 0, length: 2))
    tv.insertText("(", replacementRange: typed)
    precondition(tv.string == "()" && tv.selectedRange().location == 1, "( adds ): \(tv.string)")
    tv.insertText(")", replacementRange: typed)
    precondition(tv.string == "()" && tv.selectedRange().location == 2, ") types over the closer")
    tv.setSelectedRange(NSRange(location: 1, length: 0))
    tv.deleteBackward(nil)
    precondition(tv.string == "", "backspace in an empty pair deletes both")
    tv.insertText("ab", replacementRange: typed)
    tv.setSelectedRange(NSRange(location: 0, length: 2))
    tv.insertText("[", replacementRange: typed)
    precondition(tv.string == "[ab]" && tv.selectedRange() == NSRange(location: 1, length: 2), "[ wraps the selection")
    tv.setSelectedRange(NSRange(location: 1, length: 0))
    tv.insertText("(", replacementRange: typed)
    precondition(tv.string == "[(ab]", "no pair before a word")
    tv.insertText("", replacementRange: NSRange(location: 0, length: tv.string.utf16.count))
    tv.insertText("don", replacementRange: typed)
    tv.insertText("'", replacementRange: typed)
    precondition(tv.string == "don'", "no quote pair after a word")
    (d, tv) = open("l.rs", "")
    tv.insertText("'", replacementRange: typed)
    precondition(tv.string == "'", "no ' pair in Rust (lifetimes)")
    tv.insertText("\"", replacementRange: typed)
    precondition(tv.string == "'\"\"", "\" pairs in Rust")
    Prefs.autoClosePairs = false
    tv.insertText("", replacementRange: NSRange(location: 0, length: tv.string.utf16.count))
    tv.insertText("(", replacementRange: typed)
    precondition(tv.string == "(", "setting off: plain typing")

    // matching bracket
    let s = "f(a[b]c)" as NSString
    precondition(Pairs.match(s, caret: 8)! == (1, 7) && Pairs.match(s, caret: 1)! == (1, 7) && Pairs.match(s, caret: 4)! == (3, 5), "bracket partners")
    precondition(Pairs.match("((x)", caret: 0) == nil && Pairs.match("abc", caret: 1) == nil, "no partner, no bracket")
    (d, tv) = open("b.go", "f(a[b]c)")
    tv.setSelectedRange(NSRange(location: 8, length: 0))
    area.selectionChanged(d)
    precondition(tv.bracketPair == [1, 7], "caret after ) boxes both brackets: \(tv.bracketPair)")
    tv.setSelectedRange(NSRange(location: 0, length: 3))
    area.selectionChanged(d)
    precondition(tv.bracketPair.isEmpty, "no box with a selection")

    // save clean-up: off by default; trims line ends (not markdown), adds a final line break, keeps CRLF
    let wasTrim = UserDefaults.standard.object(forKey: "trimTrailingWhitespace"), wasNL = UserDefaults.standard.object(forKey: "insertFinalNewline")
    defer {
        for (k, v) in [("trimTrailingWhitespace", wasTrim), ("insertFinalNewline", wasNL)] { if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) } }
    }
    UserDefaults.standard.removeObject(forKey: "trimTrailingWhitespace"); UserDefaults.standard.removeObject(forKey: "insertFinalNewline")
    (d, tv) = open("t.go", "a \t\nb  ")
    area.saveCurrent()
    precondition(tv.string == "a \t\nb  ", "clean-up off by default")
    Prefs.trimTrailingWhitespace = true; Prefs.insertFinalNewline = true
    tv.setSelectedRange(NSRange(location: 7, length: 0))
    area.saveCurrent()
    precondition(tv.string == "a\nb\n" && (try? String(contentsOf: d.url, encoding: .utf8)) == "a\nb\n", "trimmed and final newline, saved: \(tv.string.debugDescription)")
    precondition(tv.selectedRange().location == 3, "caret pulled back from trimmed spaces")
    (d, tv) = open("t2.go", "a \r\nb")
    area.saveCurrent()
    precondition(tv.string == "a\r\nb\r\n", "CRLF kept: \(tv.string.debugDescription)")
    (d, tv) = open("t.md", "line  \nnext")
    area.saveCurrent()
    precondition(tv.string == "line  \nnext\n", "markdown keeps trailing spaces")
    Prefs.trimTrailingWhitespace = false; Prefs.insertFinalNewline = false

    // revert a git change: git's copy set by hand (lines and hashes, as loadBase does)
    var gitCase = 0
    func reverts(_ base: String, _ cur: String, line: Int, crlf: Bool = false) -> String {
        gitCase += 1
        let (d, tv) = open("g\(gitCase).go", cur)
        d.crlf = crlf
        d.baseLines = base.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).map(String.init)
        d.base = hashLines(base)
        precondition(area.revertHunk(d, line: line), "a change at line \(line) of \(cur.debugDescription)")
        return tv.string
    }
    precondition(reverts("a\nb\nc\n", "a\nB\nc\n", line: 1) == "a\nb\nc\n", "modified line")
    precondition(reverts("a\nb\nc\n", "a\nx\ny\nb\nc\n", line: 2) == "a\nb\nc\n", "added lines removed")
    precondition(reverts("a\nb\nc\n", "a\nc\n", line: 1) == "a\nb\nc\n", "deleted line put back")
    precondition(reverts("a\nb", "a\nB", line: 1) == "a\nb", "last line without a break")
    precondition(reverts("a\nb", "a", line: 0) == "a\nb", "deleted at the very end")
    precondition(reverts("a\r\nb\r\nc\r\n", "a\r\nB\r\nc\r\n", line: 1, crlf: true) == "a\r\nb\r\nc\r\n", "CRLF")
    (d, tv) = open("h.go", "a\nB\nc\nd\nE\n")
    d.baseLines = ["a", "b", "c", "d", "e", ""]; d.base = hashLines("a\nb\nc\nd\ne\n")
    precondition(area.hunk(d, line: 2) == nil, "no change at an unchanged line")
    let m = area.hunkMenu(d, line: 4)!
    precondition(m.items.map(\.title) == ["Before:", "e", "", "Revert Change"], "menu shows git's lines: \(m.items.map(\.title))")
    (m.items.last as! ActionItem).performAction()
    precondition(tv.string == "a\nB\nc\nd\ne\n", "menu reverts only its block")
    spin(0.02)
    d.undo.undo()
    precondition(tv.string == "a\nB\nc\nd\nE\n", "revert is one undo step")
}
