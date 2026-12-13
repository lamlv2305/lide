import AppKit
import TreeSitter

// Several selections at once (Cmd-D, Shift-Cmd-L, Opt-drag columns) and expand / shrink selection.
// NSTextView edits only the first of several selections, so typing, delete, Enter and paste are applied to each here.
// It also allows an empty range only as the sole selection: carets after the first are kept in extraCarets and drawn here.

extension EditorTextView {
    /// Every selection and extra caret, in text order.
    var ranges: [NSRange] {
        (selectedRanges.map(\.rangeValue) + extraCarets.map { NSRange(location: min($0, textStorage!.length), length: 0) }).sorted { $0.location < $1.location }
    }
    var multi: Bool { selectedRanges.count > 1 || !extraCarets.isEmpty }

    /// Several carets: the first is the text view's selection, the others are drawn by us until the selection moves.
    func setCarets(_ locs: [Int]) {
        let l = Array(Set(locs)).sorted()
        guard let first = l.first else { return }
        settingCarets = true
        setSelectedRange(NSRange(location: first, length: 0))
        settingCarets = false
        extraCarets = Array(l.dropFirst())
        setNeedsDisplay(visibleRect)
    }

    override func setSelectedRanges(_ r: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if !settingCarets, !extraCarets.isEmpty { extraCarets = []; setNeedsDisplay(visibleRect) } // a click or arrow key: back to one caret
        super.setSelectedRanges(r, affinity: affinity, stillSelecting: stillSelecting)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !extraCarets.isEmpty, let w = window else { return }
        insertionPointColor.setFill()
        for c in extraCarets where c <= textStorage!.length {
            let screen = firstRect(forCharacterRange: NSRange(location: c, length: 0), actualRange: nil)
            let r = convert(w.convertFromScreen(screen), from: nil)
            let caret = NSRect(x: r.minX, y: r.minY, width: 1.5, height: r.height)
            if caret.intersects(dirtyRect) { caret.fill() }
        }
    }

    /// One text per selection (or the same text at each). One undo step; each caret ends after its text.
    func insertAtEach(_ texts: [String]) {
        let crlf = doc?.crlf ?? false
        let edits = zip(ranges, texts.count == 1 ? Array(repeating: texts[0], count: ranges.count) : texts).map { ($0, Self.lineEndings($1, crlf: crlf)) }
        guard applyEdits(self, edits) else { return }
        var shift = 0, carets: [Int] = []
        for (r, t) in edits {
            let n = (t as NSString).length
            carets.append(r.location + shift + n)
            shift += n - r.length
        }
        setCarets(carets)
    }

    /// Backspace / Delete at every selection: a selection goes, a caret takes the character before / after it.
    func deleteAtEach(forward: Bool) {
        let s = textStorage!.mutableString as NSString
        let before = ranges // the edit moves the selection, which drops the extra carets
        var dels: [NSRange] = []
        for r in before {
            let d = r.length > 0 ? r : forward ? (r.location < s.length ? s.rangeOfComposedCharacterSequence(at: r.location) : r)
                : (r.location > 0 ? s.rangeOfComposedCharacterSequence(at: r.location - 1) : r)
            guard d.length > 0 else { continue }
            if let last = dels.last, NSMaxRange(last) >= d.location { dels[dels.count - 1] = NSUnionRange(last, d) } else { dels.append(d) }
        }
        let edits = dels.map { ($0, "") }
        guard applyEdits(self, edits) else { return }
        setCarets(before.map { mapOffset($0.location, edits) })
    }

    override func deleteForward(_ sender: Any?) { if multi { deleteAtEach(forward: true) } else { super.deleteForward(sender) } }

    /// Esc with several selections keeps the first.
    func collapseSelections() -> Bool {
        guard multi else { return false }
        setSelectedRange(ranges[0])
        return true
    }

    /// The word at or just before a caret.
    private func wordRange(at i: Int) -> NSRange? {
        guard let d = doc else { return nil }
        var start = i, end = i
        while start > 0 && d.isWordChar(at: start - 1) { start -= 1 }
        while d.isWordChar(at: end) { end += 1 }
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    /// Cmd-D: a caret selects its word; a selection adds the next match of its text (wrapping), skipping ones already selected.
    @objc func addNextOccurrence(_ sender: Any?) {
        let s = textStorage!.mutableString as NSString
        let all = selectedRanges.map(\.rangeValue).sorted { $0.location < $1.location } // extra carets are left out
        if all.count == 1, all[0].length == 0 {
            guard let w = wordRange(at: all[0].location) else { NSSound.beep(); return }
            setSelectedRange(w)
            lastAdded = w
            return
        }
        let from = lastAdded.flatMap { l in all.contains(l) ? l : nil } ?? all[all.count - 1]
        let needle = s.substring(with: from)
        guard !needle.isEmpty else { return }
        var at = NSMaxRange(from)
        for _ in 0..<2 { // after the last one, then from the top
            while at <= s.length {
                let r = s.range(of: needle, options: .literal, range: NSRange(location: at, length: s.length - at))
                guard r.location != NSNotFound else { break }
                if !all.contains(r) {
                    selectedRanges = (all + [r]).sorted { $0.location < $1.location }.map { NSValue(range: $0) }
                    lastAdded = r
                    scrollRangeToVisible(r)
                    return
                }
                at = NSMaxRange(r)
            }
            at = 0
        }
        NSSound.beep() // every match is selected
    }

    /// Shift-Cmd-L: every match of the selection (or of the word at the caret).
    @objc func selectAllOccurrences(_ sender: Any?) {
        let s = textStorage!.mutableString as NSString
        guard let first = ranges[0].length > 0 ? ranges[0] : wordRange(at: ranges[0].location) else { NSSound.beep(); return }
        let needle = s.substring(with: first)
        var out: [NSValue] = [], at = 0
        while at < s.length, out.count < 10_000 {
            let r = s.range(of: needle, options: .literal, range: NSRange(location: at, length: s.length - at))
            guard r.location != NSNotFound else { break }
            out.append(NSValue(range: r))
            at = NSMaxRange(r)
        }
        selectedRanges = out
    }

    /// Ctrl-Shift-Cmd-Right: word, then each syntax node around it (tree-sitter), else the line, then the whole file.
    @objc func expandSelection(_ sender: Any?) {
        guard let d = doc else { return }
        let sel = selectedRange(), s = textStorage!.mutableString as NSString
        var next: NSRange?
        if sel.length == 0, let w = wordRange(at: sel.location) { next = w }
        else if let t = d.syntax.ts, !d.large, let r = t.enclosing(sel) { next = r }
        else {
            let line = s.lineRange(for: sel)
            next = line != sel && line.length > sel.length ? line : NSRange(location: 0, length: s.length)
        }
        guard let n = next, n != sel else { return }
        if expandedTo != sel { expandStack = [] } // the selection moved since the last expand: start over
        expandStack.append(sel)
        expandedTo = n
        setSelectedRange(n)
    }

    /// Ctrl-Shift-Cmd-Left: back to the selection before the last expand.
    @objc func shrinkSelection(_ sender: Any?) {
        guard expandedTo == selectedRange(), let prev = expandStack.popLast() else { NSSound.beep(); return }
        expandedTo = expandStack.isEmpty ? nil : prev
        setSelectedRange(prev)
    }
}

extension TSDoc {
    /// The smallest syntax node that covers r and is bigger than it.
    func enclosing(_ r: NSRange) -> NSRange? {
        guard let t = treeRef else { return nil }
        var n = ts_node_descendant_for_byte_range(ts_tree_root_node(t), UInt32(r.location * 2), UInt32(NSMaxRange(r) * 2))
        while !ts_node_is_null(n) {
            let s = Int(ts_node_start_byte(n) / 2), e = Int(ts_node_end_byte(n) / 2)
            if s <= r.location, e >= NSMaxRange(r), e - s > r.length { return NSRange(location: s, length: e - s) }
            n = ts_node_parent(n)
        }
        return nil
    }
}

// MARK: self test

func selectionSelfTest() {
    let wasActive = Bench.active, wasPairs = UserDefaults.standard.object(forKey: "autoClosePairs")
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-sel-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer {
        Bench.active = wasActive
        if let wasPairs { UserDefaults.standard.set(wasPairs, forKey: "autoClosePairs") } else { UserDefaults.standard.removeObject(forKey: "autoClosePairs") }
        try? FileManager.default.removeItem(at: dir)
    }
    func spin(_ secs: Double, until ok: () -> Bool = { false }) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    func open(_ name: String, _ text: String) -> (Doc, EditorTextView) {
        let u = dir.appendingPathComponent(name)
        try? text.write(to: u, atomically: true, encoding: .utf8)
        area.open(u)
        return (area.current!, area.current!.textView as! EditorTextView)
    }
    let typed = NSRange(location: NSNotFound, length: 0)
    func sel(_ tv: EditorTextView) -> [NSRange] { tv.ranges }

    // Cmd-D: word, then each next match, wrapping; typing goes to all of them as one undo step
    var (d, tv) = open("a.go", "foo bar foo baz foo")
    tv.setSelectedRange(NSRange(location: 1, length: 0))
    tv.addNextOccurrence(nil)
    precondition(sel(tv) == [NSRange(location: 0, length: 3)], "first Cmd-D selects the word")
    tv.addNextOccurrence(nil); tv.addNextOccurrence(nil)
    precondition(sel(tv).map(\.location) == [0, 8, 16], "next matches added: \(sel(tv))")
    tv.addNextOccurrence(nil)
    precondition(sel(tv).count == 3, "all selected: nothing more to add")
    spin(0.02)
    tv.insertText("X", replacementRange: typed)
    precondition(tv.string == "X bar X baz X" && sel(tv) == [NSRange(location: 1, length: 0), NSRange(location: 7, length: 0), NSRange(location: 13, length: 0)], "typed at every selection: \(tv.string) \(sel(tv))")
    tv.insertText("y", replacementRange: typed)
    precondition(tv.string == "Xy bar Xy baz Xy", "carets keep typing together")
    tv.deleteBackward(nil)
    precondition(tv.string == "X bar X baz X", "backspace at every caret")
    spin(0.02)
    d.undo.undo(); d.undo.undo()
    precondition(tv.string == "foo bar foo baz foo", "undo the typing")
    tv.setSelectedRange(NSRange(location: 16, length: 3))
    tv.lastAdded = nil
    tv.addNextOccurrence(nil)
    precondition(sel(tv).map(\.location) == [0, 16], "wraps to the top")
    precondition(tv.collapseSelections() && sel(tv) == [NSRange(location: 0, length: 3)], "Esc keeps the first")
    tv.setSelectedRange(NSRange(location: 5, length: 0))
    tv.selectAllOccurrences(nil)
    precondition(sel(tv) == [NSRange(location: 4, length: 3)], "select all matches of the word at the caret")
    tv.setSelectedRange(NSRange(location: 0, length: 3))
    tv.selectAllOccurrences(nil)
    precondition(sel(tv).count == 3, "select all matches of the selection")

    // delete forward, Enter and paste with several carets; Opt-drag columns are the same thing
    (d, tv) = open("b.go", "\tab\n\tcd\n")
    tv.setCarets([1, 5])
    precondition(tv.multi && tv.extraCarets == [5], "second caret kept by us")
    tv.deleteForward(nil)
    precondition(tv.string == "\tb\n\td\n", "delete forward at each caret: \(tv.string.debugDescription)")
    _ = area.textView(tv, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    precondition(tv.string == "\t\n\tb\n\t\n\td\n", "Enter at each caret keeps each indent: \(tv.string.debugDescription)")
    let pb = NSPasteboard(name: NSPasteboard.Name("lide-sel-\(getpid())"))
    defer { pb.releaseGlobally() }
    pb.clearContents(); pb.setString("1\n2", forType: .string)
    _ = tv.readSelection(from: pb, type: .string)
    precondition(tv.string == "\t\n\t1b\n\t\n\t2d\n", "paste: one line per caret: \(tv.string.debugDescription)")
    pb.clearContents(); pb.setString("z", forType: .string)
    _ = tv.readSelection(from: pb, type: .string)
    precondition(tv.string == "\t\n\t1zb\n\t\n\t2zd\n", "paste: the same text at each")
    Prefs.autoClosePairs = true
    tv.insertText("(", replacementRange: typed)
    precondition(tv.string == "\t\n\t1z(b\n\t\n\t2z(d\n", "no auto-pair with several carets: plain insert at each")
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    precondition(!tv.multi, "moving the caret drops the extra carets")

    // expand / shrink: word, then syntax nodes outward; shrink walks back
    (d, tv) = open("c.go", "package c\n\nfunc a() {\n\tx := f(1, 2)\n}\n")
    spin(5) { d.syntax.ts != nil }
    let one = (d.ns as NSString).range(of: "1")
    tv.setSelectedRange(NSRange(location: one.location, length: 0))
    var seen: [NSRange] = []
    for _ in 0..<5 { tv.expandSelection(nil); seen.append(tv.selectedRange()) }
    let ns = d.ns
    precondition(ns.substring(with: seen[0]) == "1" && seen.contains { ns.substring(with: $0) == "(1, 2)" } && seen.contains { ns.substring(with: $0) == "f(1, 2)" }, "expand: \(seen.map { ns.substring(with: $0) })")
    precondition(zip(seen, seen.dropFirst()).allSatisfy { NSIntersectionRange($0, $1) == $0 && $1.length > $0.length }, "each step grows")
    for i in stride(from: 3, through: 0, by: -1) { tv.shrinkSelection(nil); precondition(tv.selectedRange() == seen[i], "shrink back to step \(i)") }
    tv.shrinkSelection(nil)
    precondition(tv.selectedRange() == NSRange(location: one.location, length: 0), "shrink back to the caret")
    (d, tv) = open("r.md", "# t\nsome words\n")
    tv.setSelectedRange(NSRange(location: 6, length: 0))
    tv.expandSelection(nil); tv.expandSelection(nil); tv.expandSelection(nil)
    precondition(tv.selectedRange() == NSRange(location: 0, length: 15), "no grammar: word, line, then the whole file: \(tv.selectedRange())")
}
