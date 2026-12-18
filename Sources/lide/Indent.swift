import AppKit

// MARK: settings (UserDefaults). Defaults match VS Code: tab 4, spaces, detect indentation, guides on.

extension Prefs {
    private static var d: UserDefaults { .standard }
    private static func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }

    static var tabSize: Int {
        get { let v = d.integer(forKey: "tabSize"); return v > 0 ? v : 4 }
        set { d.set(newValue, forKey: "tabSize") }
    }
    static var lineHeight: Double {
        get { let v = d.double(forKey: "lineHeight"); return v > 0 ? v : 1.5 }
        set { d.set(newValue, forKey: "lineHeight") }
    }
    static var insertSpaces: Bool { get { bool("insertSpaces", true) } set { d.set(newValue, forKey: "insertSpaces") } }
    static var detectIndentation: Bool { get { bool("detectIndentation", true) } set { d.set(newValue, forKey: "detectIndentation") } }
    static var indentGuides: Bool { get { bool("indentGuides", true) } set { d.set(newValue, forKey: "indentGuides") } }
    static var wordWrap: Bool { get { bool("wordWrap", false) } set { d.set(newValue, forKey: "wordWrap") } }
}

// MARK: indentation

enum Indent {
    /// Column reached after the characters in from..<to (a tab jumps to the next tab stop).
    static func column(_ s: NSString, from: Int, to: Int, tab: Int) -> Int {
        var col = 0
        for i in from..<to { col = s.character(at: i) == 9 ? col + tab - col % tab : col + 1 }
        return col
    }

    /// Leading whitespace of one line in columns; nil for a blank line.
    static func columns(_ s: NSString, line r: NSRange, tab: Int) -> Int? {
        var col = 0, i = r.location
        let end = min(NSMaxRange(r), r.location + 400) // ponytail: indents past 400 chars count as 400
        while i < end {
            switch s.character(at: i) {
            case 32: col += 1
            case 9: col += tab - col % tab
            case 10, 13: return nil
            default: return col
            }
            i += 1
        }
        return i == NSMaxRange(r) ? nil : col
    }

    /// Blank lines take the deeper of the nearest lines above and below, so guides run through them.
    static func fill(_ cols: [Int?]) -> [Int] {
        var below = [Int](repeating: 0, count: cols.count), next = 0
        for i in stride(from: cols.count - 1, through: 0, by: -1) { if let c = cols[i] { next = c }; below[i] = next }
        var above = 0
        return cols.indices.map { i in
            if let c = cols[i] { above = c; return c }
            return max(above, below[i])
        }
    }

    /// Tabs or spaces, and the space step, guessed from the first lines like VS Code; nil if nothing is indented.
    static func detect(_ s: NSString, tab: Int, maxLines: Int = 2000) -> (tabs: Bool, step: Int)? {
        var tabs = 0, spaces = 0, prev = 0, lines = 0, start = 0
        var steps: [Int: Int] = [:]
        while start < s.length && lines < maxLines {
            let r = s.lineRange(for: NSRange(location: start, length: 0))
            let c0 = s.character(at: r.location)
            if c0 == 9 { tabs += 1 } else if c0 == 32 { spaces += 1 }
            if c0 != 9, let c = columns(s, line: r, tab: tab) {
                let step = c - prev
                if step == 2 || step == 4 || step == 8 { steps[step, default: 0] += 1 } // " * " comment lines move by 1: ignored
                prev = c
            }
            start = NSMaxRange(r)
            lines += 1
        }
        if tabs > spaces { return (true, tab) }
        guard let best = steps.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }) else { return nil }
        return (false, best.key)
    }
}

/// Tab / Shift-Tab: shift a column selection (Option-drag) or every selected line by `unit`. False: let Tab insert as usual.
func indentBlock(_ tv: NSTextView, unit: String, out: Bool) -> Bool {
    var ranges = tv.selectedRanges.map(\.rangeValue)
    let s = tv.textStorage!.string as NSString
    let width = unit == "\t" ? Prefs.tabSize : (unit as NSString).length // most spaces one outdent removes
    let column = ranges.count > 1
    var edits: [NSRange] = []
    if column {
        if ranges.contains(where: { $0.length > 0 }) { ranges.removeAll { $0.length == 0 } } // lines too short to reach the column
        edits = ranges.map { r in // outdent: whitespace just left of the block
            guard out else { return NSRange(location: r.location, length: 0) }
            var n = 0
            if r.location > 0 && s.character(at: r.location - 1) == 9 { n = 1 }
            else { while n < width && r.location - n > 0 && s.character(at: r.location - n - 1) == 32 { n += 1 } }
            return NSRange(location: r.location - n, length: n)
        }
    } else {
        let sel = ranges[0]
        guard out || s.substring(with: sel).contains("\n") else { return false }
        let lines = s.lineRange(for: sel)
        var loc = lines.location
        repeat { // outdent: leading whitespace; indent: skip empty lines
            let line = s.lineRange(for: NSRange(location: loc, length: 0))
            if out {
                var n = 0
                if loc < s.length && s.character(at: loc) == 9 { n = 1 }
                else { while n < width && loc + n < s.length && s.character(at: loc + n) == 32 { n += 1 } }
                edits.append(NSRange(location: loc, length: n))
            } else if loc < s.length && ![10, 13].contains(s.character(at: loc)) {
                edits.append(NSRange(location: loc, length: 0))
            }
            loc = NSMaxRange(line)
        } while loc < NSMaxRange(lines)
    }
    let texts = edits.map { _ in out ? "" : unit }
    guard edits.contains(where: { $0.length > 0 }) || !out, !edits.isEmpty,
          tv.shouldChangeText(inRanges: edits.map { NSValue(range: $0) }, replacementStrings: texts) else { return true }
    let ts = tv.textStorage!
    ts.beginEditing()
    for (r, t) in zip(edits, texts).reversed() { ts.replaceCharacters(in: r, with: t) }
    ts.endEditing()
    tv.didChangeText()
    if column {
        var shift = 0
        tv.selectedRanges = zip(ranges, zip(edits, texts)).map { r, e in
            shift += (e.1 as NSString).length - e.0.length
            return NSValue(range: NSRange(location: r.location + shift, length: r.length))
        }
    } else { // move both ends by the edits before them
        let map = { (p: Int) in p + zip(edits, texts).filter { $0.0.location < p }.reduce(0) { $0 + ($1.1 as NSString).length - (min(NSMaxRange($1.0), p) - $1.0.location) } }
        let a = map(ranges[0].location), b = map(NSMaxRange(ranges[0]))
        tv.setSelectedRange(NSRange(location: a, length: b - a))
    }
    return true
}

/// The editor's text view: indent guides and diagnostic squiggles behind the text, plus the key and mouse hooks of EditorWiring.swift.
final class EditorTextView: NSTextView {
    weak var doc: Doc?
    var onFinder: ((Int) -> Void)? // NSTextFinder.Action raw value of the menu item: Cmd-F, Cmd-G, Shift-Cmd-G
    var onKey: ((NSEvent) -> Bool)? // true = handled (completion keys, F12, Ctrl-Space, Esc)
    var onCmdClick: ((Int) -> Bool)? // character index under the pointer
    var onHover: ((Int?) -> Void)? // character under the pointer, nil when none
    private var hoverArea: NSTrackingArea?
    var bracketPair: [Int] = [] // the bracket at the caret and its partner, boxed
    var lastAdded: NSRange? // the selection Cmd-D added last: the next search starts after it
    var expandStack: [NSRange] = [], expandedTo: NSRange? // expand selection history, for shrink
    var extraCarets: [Int] = [] // carets after the first when several are empty (NSTextView can't hold them)
    var settingCarets = false
    var linkRange: NSRange? // the word underlined while Cmd is held over it (EditorLink.swift)
    var hasHints = false, hintWindow = NSRange(location: 0, length: 0), hintRoom: CGFloat = 0, hintWork: DispatchWorkItem? // inlay hints (InlayHints.swift)
    var blame: (line: Int, version: Int, text: String)? // inline blame of the caret's line (EditorGit.swift)
    var symbolMarks: [NSRange] = [] // the name under the caret, everywhere in the file (EditorHighlight.swift)
    var linkProbe: (range: NSRange, version: Int, ok: Bool?)? // the server's answer for the word under the pointer; nil ok: asked, no answer yet

    /// VS Code dark: editorIndentGuide.background; on a light editor the same line in black.
    var guideColor: NSColor { Style.pal(effectiveAppearance).dark ? NSColor(white: 1, alpha: 0.1) : NSColor(white: 0, alpha: 0.1) }

    override func performTextFinderAction(_ sender: Any?) {
        let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSControl)?.tag ?? 1
        if let f = onFinder { f(tag) } else { super.performTextFinderAction(sender) }
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSResponder.performTextFinderAction(_:)) { return onFinder != nil } // usesFindBar is off, so AppKit would grey these out
        return super.validateUserInterfaceItem(item)
    }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(NSResponder.performTextFinderAction(_:)) { return onFinder != nil }
        return super.validateMenuItem(item)
    }

    /// Text typed, pasted or dropped takes the file's line endings (a CRLF file stays CRLF).
    static func lineEndings(_ s: String, crlf: Bool) -> String {
        guard s.contains("\n") || s.contains("\r\n") else { return s }
        let lf = s.replacingOccurrences(of: "\r\n", with: "\n")
        return crlf ? lf.replacingOccurrences(of: "\n", with: "\r\n") : lf
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard let d = doc else { return super.insertText(string, replacementRange: replacementRange) }
        if multi, replacementRange.location == NSNotFound, !hasMarkedText() { // NSTextView would type into the first selection only
            if let s = string as? String { insertAtEach([s]); return }
            if let a = string as? NSAttributedString { insertAtEach([a.string]); return }
        }
        if let s = string as? String, typePair(s, replacementRange: replacementRange) { return }
        if let s = string as? String { super.insertText(Self.lineEndings(s, crlf: d.crlf), replacementRange: replacementRange) }
        else if let a = string as? NSAttributedString { super.insertText(Self.lineEndings(a.string, crlf: d.crlf), replacementRange: replacementRange) }
        else { super.insertText(string, replacementRange: replacementRange) }
    }

    /// Paste and drop: plain text through insertText, so it gets the line endings and one undo step.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard doc != nil, type == .string, let s = pboard.string(forType: .string) else { return super.readSelection(from: pboard, type: type) }
        if multi { // one line per selection when the counts match, else the whole text at each
            let lines = s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            insertAtEach(lines.count == ranges.count ? lines : [s])
            return true
        }
        insertText(s, replacementRange: selectedRange())
        return true
    }

    // Files dropped on the text open like anywhere else in the window, instead of inserting their paths.
    private func fileDrop(_ s: NSDraggingInfo) -> RootView? { RootView.fileURLs(s.draggingPasteboard).isEmpty ? nil : window?.contentView as? RootView }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { fileDrop(s)?.draggingEntered(s) ?? super.draggingEntered(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { fileDrop(s)?.draggingUpdated(s) ?? super.draggingUpdated(s) }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool { fileDrop(s)?.performDragOperation(s) ?? super.performDragOperation(s) }

    /// Typing never carries a hint's gap or label on (they sit on the character before the caret).
    override var typingAttributes: [NSAttributedString.Key: Any] {
        get { super.typingAttributes }
        set { super.typingAttributes = newValue.filter { $0.key != .kern && $0.key != .lideHint } }
    }

    override func keyDown(with e: NSEvent) {
        if onKey?(e) == true { return }
        super.keyDown(with: e)
    }

    /// The character under the pointer, nil past the end of a line or below the text.
    func charIndex(at e: NSEvent) -> Int? { charIndex(atWindowPoint: e.locationInWindow) }

    func charIndex(atWindowPoint wp: NSPoint) -> Int? {
        guard let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 else { return nil }
        let p = convert(wp, from: nil), o = textContainerOrigin
        let pt = NSPoint(x: p.x - o.x, y: p.y - o.y)
        var frac: CGFloat = 0
        let g = lm.glyphIndex(for: pt, in: tc, fractionOfDistanceThroughGlyph: &frac)
        guard g < lm.numberOfGlyphs, lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).contains(pt) else { return nil }
        return lm.characterIndexForGlyph(at: g)
    }

    override func mouseDown(with e: NSEvent) {
        updateLink(cmd: false)
        if clickFoldMarker(e) { return }
        if e.modifierFlags.contains(.command), let h = onCmdClick, let i = charIndex(at: e), h(i) { return }
        super.mouseDown(with: e)
    }
    override func mouseMoved(with e: NSEvent) { super.mouseMoved(with: e); onHover?(charIndex(at: e)); updateLink(cmd: e.modifierFlags.contains(.command)) }
    override func mouseExited(with e: NSEvent) { super.mouseExited(with: e); onHover?(nil); updateLink(cmd: false) }
    override func flagsChanged(with e: NSEvent) { super.flagsChanged(with: e); updateLink(cmd: e.modifierFlags.contains(.command)) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = hoverArea { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(a)
        hoverArea = a
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawSymbolMarks(in: rect)
        drawHints(in: rect)
        drawSquiggles(in: rect)
        drawDiagMessages(in: rect)
        drawBracketMatch(in: rect)
        drawBlame(in: rect)
        drawFoldMarkers(in: rect)
        guard Prefs.indentGuides, let d = doc, let lm = layoutManager, let tc = textContainer else { return }
        let ns = d.ns
        guard ns.length > 0 else { return }
        let o = textContainerOrigin
        let chars = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc), actualGlyphRange: nil)
        let starts = d.starts
        let first = Doc.lineIndex(starts, chars.location), last = Doc.lineIndex(starts, NSMaxRange(chars))
        let lo = max(0, first - 50), hi = min(starts.count - 1, last + 50) // neighbors for blank lines at the edges
        let tab = Prefs.tabSize
        let cols = Indent.fill((lo...hi).map { i in
            let end = i + 1 < starts.count ? starts[i + 1] : ns.length
            return Indent.columns(ns, line: NSRange(location: starts[i], length: end - starts[i]), tab: tab)
        })
        let x0 = o.x + tc.lineFragmentPadding, step = max(1, d.indentStep)
        guideColor.setFill()
        for i in first...last where starts[i] < ns.length && (d.folds.isEmpty || !d.isHidden(starts[i])) {
            let c = cols[i - lo]
            guard c > 0 else { continue }
            let lr = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: starts[i]), effectiveRange: nil)
            let h = d.lineHeight(i, first: lr) // through every row of a wrapped line
            for col in stride(from: 0, to: c, by: step) {
                NSRect(x: (x0 + CGFloat(col) * d.charWidth).rounded(), y: lr.minY + o.y, width: 1, height: h).fill()
            }
        }
    }

    /// The worst diagnostic's first message line after the end of each line in view, in the severity color.
    private func drawDiagMessages(in rect: NSRect) {
        guard let d = doc, let lm = layoutManager, let tc = textContainer, let font, d.ns.length > 0 else { return }
        let o = textContainerOrigin, ns = d.ns, s = d.starts
        let vis = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc), actualGlyphRange: nil)
        let pal = Style.pal(effectiveAppearance)
        for (line, m) in d.diagMarks(in: vis) where m.severity <= 2 && (d.folds.isEmpty || !d.isHidden(s[line])) { // errors and warnings; hints and info would crowd the code
            var end = line + 1 < s.count ? s[line + 1] : ns.length
            while end > s[line], ns.character(at: end - 1) == 10 || ns.character(at: end - 1) == 13 { end -= 1 }
            let used = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: max(s[line], end - 1)), effectiveRange: nil)
            let x = (end > s[line] ? used.maxX : used.minX) + o.x + d.charWidth * 3
            let msg = m.message.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            (msg as NSString).draw(at: NSPoint(x: x, y: used.minY + o.y),
                                   withAttributes: [.font: font, .foregroundColor: pal.severity(m.severity).withAlphaComponent(0.75)])
        }
    }

    /// A wavy line under every DiagMark run in view, in the severity color. The marks are temporary attributes, so they move with edits.
    private func drawSquiggles(in rect: NSRect) {
        guard let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 else { return }
        let o = textContainerOrigin
        let vis = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc), actualGlyphRange: nil)
        let pal = Style.pal(effectiveAppearance)
        var i = vis.location
        while i < NSMaxRange(vis) {
            var run = NSRange(location: 0, length: 0)
            let v = lm.temporaryAttribute(.lideDiag, atCharacterIndex: i, longestEffectiveRange: &run, in: vis)
            if let m = v as? DiagMark, doc.map({ $0.folds.isEmpty || !$0.isHidden(run.location) }) ?? true {
                pal.severity(m.severity).setStroke()
                let glyphs = lm.glyphRange(forCharacterRange: NSIntersectionRange(run, vis), actualCharacterRange: nil)
                lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { r, _ in
                    let y = r.maxY + o.y - 3, x0 = r.minX + o.x, x1 = r.maxX + o.x
                    let path = NSBezierPath()
                    path.lineWidth = 1
                    path.move(to: NSPoint(x: x0, y: y))
                    var x = x0, up = true
                    while x < x1 { x = min(x + 2, x1); path.line(to: NSPoint(x: x, y: y + (up ? -1.5 : 1.5))); up.toggle() }
                    path.stroke()
                }
            }
            i = max(NSMaxRange(run), i + 1)
        }
    }
}
