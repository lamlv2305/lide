import AppKit

// Line and pair editing: toggle comment, move and duplicate lines, auto-closed pairs, the matching bracket.

extension Prefs {
    static var autoClosePairs: Bool {
        get { UserDefaults.standard.object(forKey: "autoClosePairs") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoClosePairs") }
    }
    static var trimTrailingWhitespace: Bool {
        get { UserDefaults.standard.object(forKey: "trimTrailingWhitespace") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "trimTrailingWhitespace") }
    }
    static var insertFinalNewline: Bool {
        get { UserDefaults.standard.object(forKey: "insertFinalNewline") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "insertFinalNewline") }
    }
    static var formatOnSave: Bool {
        get { UserDefaults.standard.object(forKey: "formatOnSave") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "formatOnSave") }
    }
}

/// Replace non-overlapping ranges as one undo step. False when the view refuses (read-only) or there is nothing to do.
@discardableResult
func applyEdits(_ tv: NSTextView, _ edits: [(NSRange, String)]) -> Bool {
    let sorted = edits.sorted { $0.0.location < $1.0.location }
    guard !sorted.isEmpty, tv.shouldChangeText(inRanges: sorted.map { NSValue(range: $0.0) }, replacementStrings: sorted.map(\.1)) else { return false }
    let ts = tv.textStorage!
    ts.beginEditing()
    for (r, t) in sorted.reversed() { ts.replaceCharacters(in: r, with: t) }
    ts.endEditing()
    tv.didChangeText()
    return true
}

/// Where an offset lands after edits (old ranges, ascending). Inside a removed range: its start.
/// before: text inserted exactly at the offset goes after it (a selection's start keeps the new text inside).
func mapOffset(_ o: Int, _ edits: [(NSRange, String)], before: Bool = false) -> Int {
    var shift = 0
    for (r, t) in edits {
        if r.location > o || (r.location == o && (r.length > 0 || before)) { break }
        if NSMaxRange(r) <= o { shift += (t as NSString).length - r.length } else { return r.location + shift }
    }
    return o + shift
}

enum LineEdit {
    /// Save clean-up: spaces and tabs at line ends, and a line break at the end of a non-empty file.
    static func cleanup(_ s: NSString, trim: Bool, finalNewline: Bool, eol: String) -> [(NSRange, String)] {
        var edits: [(NSRange, String)] = []
        if trim {
            var i = 0
            while i < s.length {
                let line = s.lineRange(for: NSRange(location: i, length: 0))
                let end = NSMaxRange(line) - (ending(s, line) as NSString).length
                var j = end
                while j > line.location, [9, 32].contains(s.character(at: j - 1)) { j -= 1 }
                if j < end { edits.append((NSRange(location: j, length: end - j), "")) }
                i = NSMaxRange(line)
            }
        }
        if finalNewline, s.length > 0, ![10, 13].contains(s.character(at: s.length - 1)) { edits.append((NSRange(location: s.length, length: 0), eol)) }
        return edits
    }

    /// Whole lines under the selection. A selection that ends at a line start leaves that line out.
    static func lines(_ s: NSString, _ sel: NSRange) -> NSRange {
        var r = sel
        if r.length > 0, [10, 13].contains(s.character(at: NSMaxRange(r) - 1)) { r.length -= 1 }
        return s.lineRange(for: r)
    }

    /// The line break a line ends with: "", "\n", "\r\n" or "\r".
    static func ending(_ s: NSString, _ line: NSRange) -> String {
        let e = NSMaxRange(line)
        if line.length >= 2, s.substring(with: NSRange(location: e - 2, length: 2)) == "\r\n" { return "\r\n" }
        if line.length >= 1, [10, 13].contains(s.character(at: e - 1)) { return s.substring(with: NSRange(location: e - 1, length: 1)) }
        return ""
    }

    /// Comment edits for the selected lines, or uncomment edits when every non-blank line is already commented.
    static func toggleComment(_ s: NSString, _ sel: NSRange, marker: String) -> [(NSRange, String)] {
        let block = lines(s, sel), m = marker as NSString
        var rows: [(start: Int, text: Int)] = [] // non-blank lines: line start, first non-blank character
        var loc = block.location
        repeat {
            let line = s.lineRange(for: NSRange(location: loc, length: 0))
            var i = loc
            while i < NSMaxRange(line), [9, 32].contains(s.character(at: i)) { i += 1 }
            if i < NSMaxRange(line), ![10, 13].contains(s.character(at: i)) { rows.append((loc, i)) }
            loc = NSMaxRange(line)
        } while loc < NSMaxRange(block)
        guard !rows.isEmpty else { return [] }
        func commented(_ i: Int) -> Bool { i + m.length <= s.length && s.substring(with: NSRange(location: i, length: m.length)) == marker }
        if rows.allSatisfy({ commented($0.text) }) {
            return rows.map { r in
                let after = r.text + m.length
                let space = after < s.length && s.character(at: after) == 32 ? 1 : 0
                return (NSRange(location: r.text, length: m.length + space), "")
            }
        }
        let indent = rows.map { $0.text - $0.start }.min()!
        return rows.map { (NSRange(location: $0.start + indent, length: 0), marker + " ") }
    }

    /// Swap the selected lines with the line above or below: (range, new text, where the selection's first line now starts).
    static func move(_ s: NSString, _ sel: NSRange, up: Bool) -> (NSRange, String, Int)? {
        let block = lines(s, sel)
        let a: NSRange, b: NSRange
        if up {
            guard block.location > 0 else { return nil }
            a = s.lineRange(for: NSRange(location: block.location - 1, length: 0)); b = block
        } else {
            guard NSMaxRange(block) < s.length else { return nil }
            a = block; b = s.lineRange(for: NSRange(location: NSMaxRange(block), length: 0))
        }
        let ea = ending(s, a), aBody = s.substring(with: NSRange(location: a.location, length: a.length - (ea as NSString).length))
        let bText = s.substring(with: b)
        let bLast = ending(s, b).isEmpty // b is the last line, without a line break
        let text = bLast ? bText + ea + aBody : bText + s.substring(with: a)
        let aStart = a.location + (bText as NSString).length + (bLast ? (ea as NSString).length : 0)
        return (NSRange(location: a.location, length: a.length + b.length), text, up ? a.location : aStart)
    }

    /// Copy the selected lines below (or above) them: (insert at, text, how far the selection moves).
    static func duplicate(_ s: NSString, _ sel: NSRange, up: Bool, eol: String) -> (Int, String, Int) {
        let block = lines(s, sel)
        let text = s.substring(with: block)
        if ending(s, block).isEmpty { // last line, no line break
            return up ? (block.location, text + eol, 0) : (NSMaxRange(block), eol + text, (eol + text as NSString).length)
        }
        return up ? (block.location, text, 0) : (NSMaxRange(block), text, block.length)
    }
}

enum Pairs {
    static let closer: [unichar: unichar] = [40: 41, 91: 93, 123: 125, 34: 34, 39: 39, 96: 96] // ( [ { " ' `
    static let closers: Set<unichar> = [41, 93, 125]

    enum Action: Equatable { case pair, wrap, skip }

    /// What typing c at sel does with auto-closed pairs. nil: a plain insert.
    static func action(_ c: unichar, _ s: NSString, _ sel: NSRange, lang: Lang?) -> Action? {
        let next: unichar? = NSMaxRange(sel) < s.length ? s.character(at: NSMaxRange(sel)) : nil
        let quote = c == 34 || c == 39 || c == 96
        if sel.length == 0, next == c, closers.contains(c) || quote { return .skip }
        guard closer[c] != nil, !(c == 39 && lang == .rust) else { return nil } // 'a is a Rust lifetime
        if sel.length > 0 { return .wrap }
        let free = next.map { [9, 10, 13, 32, 41, 93, 125, 44, 59, 58].contains($0) } ?? true // space, line end, ) ] } , ; :
        guard free else { return nil }
        if quote, sel.location > 0 {
            let prev = s.character(at: sel.location - 1)
            if prev == c || prev == 92 || isWord(prev) { return nil } // don't, foo", \"
        }
        return .pair
    }

    /// Backspace between an empty pair deletes both.
    static func emptyPair(_ s: NSString, _ caret: Int) -> Bool {
        guard caret > 0, caret < s.length, let close = closer[s.character(at: caret - 1)] else { return false }
        return s.character(at: caret) == close
    }

    static func isWord(_ c: unichar) -> Bool { c == 95 || (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c > 127 }

    /// The bracket just before or at the caret and its partner. Strings and comments are not skipped; gives up after limit chars.
    static func match(_ s: NSString, caret: Int, limit: Int = 20_000) -> (Int, Int)? {
        let open: [unichar: unichar] = [40: 41, 91: 93, 123: 125], close: [unichar: unichar] = [41: 40, 93: 91, 125: 123]
        for i in [caret - 1, caret] where i >= 0 && i < s.length {
            let c = s.character(at: i)
            if let want = open[c] {
                var depth = 0, j = i + 1
                while j < min(s.length, i + limit) {
                    let x = s.character(at: j)
                    if x == c { depth += 1 } else if x == want { if depth == 0 { return (i, j) }; depth -= 1 }
                    j += 1
                }
                return nil
            }
            if let want = close[c] {
                var depth = 0, j = i - 1
                while j >= max(0, i - limit) {
                    let x = s.character(at: j)
                    if x == c { depth += 1 } else if x == want { if depth == 0 { return (j, i) }; depth -= 1 }
                    j -= 1
                }
                return nil
            }
        }
        return nil
    }
}

// Menu actions go to the first responder, so they only run (and their keys only fire) while the editor has focus.
extension EditorTextView {
    private var eol: String { doc?.crlf == true ? "\r\n" : "\n" }

    @objc func toggleComment(_ sender: Any?) {
        guard let marker = doc?.lang?.pack.lineComment else { NSSound.beep(); return }
        let s = textStorage!.mutableString as NSString, sel = selectedRange()
        let edits = LineEdit.toggleComment(s, sel, marker: marker).sorted { $0.0.location < $1.0.location }
        guard applyEdits(self, edits) else { return }
        let a = mapOffset(sel.location, edits, before: sel.length > 0)
        setSelectedRange(NSRange(location: a, length: max(0, mapOffset(NSMaxRange(sel), edits) - a)))
    }

    @objc func moveLineUp(_ sender: Any?) { moveLines(up: true) }
    @objc func moveLineDown(_ sender: Any?) { moveLines(up: false) }
    @objc func duplicateLineUp(_ sender: Any?) { duplicateLines(up: true) }
    @objc func duplicateLineDown(_ sender: Any?) { duplicateLines(up: false) }

    private func moveLines(up: Bool) {
        let s = textStorage!.mutableString as NSString, sel = selectedRange()
        let first = LineEdit.lines(s, sel).location
        guard let (r, text, newFirst) = LineEdit.move(s, sel, up: up), applyEdits(self, [(r, text)]) else { return }
        let loc = sel.location - first + newFirst
        setSelectedRange(NSRange(location: loc, length: min(sel.length, textStorage!.length - loc))) // the block may have lost its last line break
        scrollRangeToVisible(selectedRange())
    }

    private func duplicateLines(up: Bool) {
        let s = textStorage!.mutableString as NSString, sel = selectedRange()
        let (at, text, shift) = LineEdit.duplicate(s, sel, up: up, eol: eol)
        guard applyEdits(self, [(NSRange(location: at, length: 0), text)]) else { return }
        setSelectedRange(NSRange(location: sel.location + shift, length: sel.length))
        scrollRangeToVisible(selectedRange())
    }

    /// Typing one character with auto-closed pairs on. True when handled.
    func typePair(_ str: String, replacementRange: NSRange) -> Bool {
        guard Prefs.autoClosePairs, let d = doc, replacementRange.location == NSNotFound, !hasMarkedText(), selectedRanges.count == 1 else { return false }
        let u = Array(str.utf16)
        guard u.count == 1 else { return false }
        let s = textStorage!.mutableString as NSString, sel = selectedRange()
        switch Pairs.action(u[0], s, sel, lang: d.lang) {
        case .skip?:
            setSelectedRange(NSRange(location: sel.location + 1, length: 0))
        case .pair?:
            super.insertText(str + String(utf16CodeUnits: [Pairs.closer[u[0]]!], count: 1), replacementRange: sel)
            setSelectedRange(NSRange(location: sel.location + 1, length: 0))
        case .wrap?:
            let inner = s.substring(with: sel)
            super.insertText(str + inner + String(utf16CodeUnits: [Pairs.closer[u[0]]!], count: 1), replacementRange: sel)
            setSelectedRange(NSRange(location: sel.location + 1, length: (inner as NSString).length))
        case nil:
            return false
        }
        return true
    }

    override func deleteBackward(_ sender: Any?) {
        if multi { deleteAtEach(forward: false); return }
        let sel = selectedRange()
        if Prefs.autoClosePairs, doc != nil, selectedRanges.count == 1, sel.length == 0, Pairs.emptyPair(textStorage!.mutableString, sel.location) {
            insertText("", replacementRange: NSRange(location: sel.location - 1, length: 2))
            return
        }
        super.deleteBackward(sender)
    }

    /// Box the bracket at the caret and its partner (drawn in drawBackground).
    func updateBracketMatch() {
        let s = textStorage!.mutableString as NSString, sel = selectedRange()
        let pair = (sel.length == 0 && selectedRanges.count == 1) ? Pairs.match(s, caret: sel.location).map { [$0.0, $0.1] } ?? [] : []
        guard pair != bracketPair else { return }
        (bracketPair + pair).forEach { setNeedsDisplay(charRect($0).insetBy(dx: -2, dy: -2)) }
        bracketPair = pair
    }

    func charRect(_ i: Int) -> NSRect {
        guard let lm = layoutManager, let tc = textContainer, i < textStorage!.length else { return .zero }
        let g = lm.glyphRange(forCharacterRange: NSRange(location: i, length: 1), actualCharacterRange: nil)
        return lm.boundingRect(forGlyphRange: g, in: tc).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    func drawBracketMatch(in rect: NSRect) {
        guard !bracketPair.isEmpty else { return }
        let dark = Style.pal(effectiveAppearance).dark
        for i in bracketPair {
            let r = charRect(i)
            guard r.intersects(rect) else { continue }
            let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 2, yRadius: 2)
            NSColor(white: dark ? 1 : 0, alpha: 0.08).setFill(); p.fill()
            NSColor(white: dark ? 1 : 0, alpha: 0.35).setStroke(); p.stroke()
        }
    }
}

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
