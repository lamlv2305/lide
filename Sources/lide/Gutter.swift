import AppKit

/// Lines that differ from git's staged copy, as current line numbers (0-based).
struct LineMarks: Equatable {
    var added = IndexSet()
    var modified = IndexSet()
    var deleted = IndexSet() // lines were removed just above this line

    /// Old lines r were replaced by n new lines: drop their marks and move the ones below.
    mutating func edit(lines r: Range<Int>, becomes n: Int) {
        for kp in [\LineMarks.added, \.modified, \.deleted] as [WritableKeyPath<LineMarks, IndexSet>] {
            self[keyPath: kp].remove(integersIn: r)
            self[keyPath: kp].shift(startingAt: r.upperBound, by: n - r.count)
        }
    }
}

/// VS Code style scrollbars: thin, no track, shown only while scrolling, whatever the macOS setting says.
final class OverlayScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style { get { .overlay } set {} }
    override var scrollerKnobStyle: NSScroller.KnobStyle { get { .light } set {} }

    /// True while the text starts right of the gutter (the clip's origin is minus the left inset).
    var atLeftEdge: Bool { contentView.bounds.origin.x == -contentView.contentInsets.left }

    /// The ruler becomes the left inset only when the scroll view is laid out. A doc opened before that (or a gutter that grew)
    /// sat at x = 0, under the line numbers: whoever is at the left edge stays at the left edge when the inset changes.
    /// The minimap, inside the scroll view as in VS Code: the text stops at its left edge, the overlay scroller floats over its right edge.
    var side: NSView? {
        didSet {
            if oldValue !== side { oldValue?.removeFromSuperview() }
            if let side, side.superview !== self { addSubview(side, positioned: .below, relativeTo: verticalScroller) }
            tile()
        }
    }

    override func tile() {
        let was = atLeftEdge
        // with the map, super sets the clip full width and then it is narrowed: two frame changes, each one a fitWidth and a new
        // tile (a loop that froze the app). Quiet while tiling; turning posts back on sends one notice if the frame really changed.
        if side != nil { contentView.postsFrameChangedNotifications = false }
        super.tile()
        if let side { // the clip gives up the map's width on the right
            var c = contentView.frame
            c.size.width = max(0, c.width - side.frame.width)
            contentView.frame = c
            side.frame = NSRect(x: c.maxX, y: c.minY, width: side.frame.width, height: c.height)
            contentView.postsFrameChangedNotifications = true
        }
        if was, !atLeftEdge {
            contentView.scroll(to: NSPoint(x: -contentView.contentInsets.left, y: contentView.bounds.origin.y))
            reflectScrolledClipView(contentView)
        }
    }
}

/// Line numbers plus VS Code style change bars, drawn left of the editor.
final class Gutter: NSRulerView {
    weak var doc: Doc?
    convenience init(doc: Doc) { self.init(doc: doc, scroll: doc.scroll, client: doc.textView) }

    /// client: the file's own text view, or the split's second view on the same text.
    init(doc: Doc, scroll: NSScrollView, client: NSTextView) {
        self.doc = doc
        super.init(scrollView: scroll, orientation: .verticalRuler)
        clientView = client
        ruleThickness = 40
    }
    private var tv: NSTextView? { clientView as? NSTextView ?? doc?.textView }

    required init(coder: NSCoder) { fatalError() }

    var onFold: ((Int) -> Void)? // a click in the fold column, with its line

    override var isFlipped: Bool { true }

    /// Folded: pointing right; open and foldable: pointing down (VS Code's chevrons).
    private func drawArrow(_ folded: Bool, x: CGFloat, midY: CGFloat, _ pal: Pal) {
        let p = NSBezierPath(), k: CGFloat = 3.5
        if folded { p.move(to: NSPoint(x: x - k / 2, y: midY - k)); p.line(to: NSPoint(x: x + k / 2, y: midY)); p.line(to: NSPoint(x: x - k / 2, y: midY + k)) }
        else { p.move(to: NSPoint(x: x - k, y: midY - k / 2)); p.line(to: NSPoint(x: x, y: midY + k / 2)); p.line(to: NSPoint(x: x + k, y: midY - k / 2)) }
        p.lineWidth = 1.3
        (folded ? pal.lineNoActive : pal.lineNo).setStroke()
        p.stroke()
    }

    private var numberFont: NSFont { .monospacedDigitSystemFont(ofSize: (Prefs.font.pointSize * 0.92).rounded(), weight: .regular) }

    /// Wide enough for the biggest line number.
    func updateThickness() {
        guard let d = doc else { return }
        let digits = max(3, String(max(d.starts.count, d.expectedLines)).count) // never narrower than the guess: a width change relayouts
        let w = ("8" as NSString).size(withAttributes: [.font: numberFont]).width
        let t = (CGFloat(digits) * w + 24 + Gutter.foldW).rounded()
        if t != ruleThickness, let sv = scrollView {
            let clip = sv.contentView, delta = t - ruleThickness
            let left = (sv as? OverlayScrollView)?.atLeftEdge ?? false // tile() keeps those at the left edge itself
            ruleThickness = t
            sv.tile()
            if !left { // keep the same text under the eye when the gutter grows or shrinks
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x - delta, y: clip.bounds.origin.y))
                sv.reflectScrolledClipView(clip)
            }
        }
        d.fitWidth()
    }

    static let foldW: CGFloat = 14 // the fold column, between the change bars and the text
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } } // fold arrows show while the pointer is here
    private var area: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(a)
        area = a
    }
    override func mouseEntered(with e: NSEvent) { hovering = true }
    override func mouseExited(with e: NSEvent) { hovering = false }

    /// A click on a fold arrow folds or opens; on a change bar: what git had there, and Revert.
    override func mouseDown(with e: NSEvent) {
        guard let d = doc, let tv else { return }
        let i = tv.characterIndexForInsertion(at: tv.convert(convert(e.locationInWindow, from: nil), from: self))
        let line = Doc.lineIndex(d.starts, min(i, d.ns.length))
        if convert(e.locationInWindow, from: nil).x >= ruleThickness - Gutter.foldW { onFold?(line); return }
        guard d.marks.added.contains(line) || d.marks.modified.contains(line) || d.marks.deleted.contains(line),
              let m = d.gutterMenu?(line) else { return }
        m.popUp(positioning: nil, at: convert(e.locationInWindow, from: nil), in: self)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        Theme.background.setFill()
        bounds.fill()
        guard let d = doc, let tv, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        let ns = d.ns
        let starts = d.starts
        var visible = tv.visibleRect
        visible.origin.y -= tv.textContainerOrigin.y
        let chars = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: visible, in: tc), actualGlyphRange: nil)
        let origin = convert(NSPoint.zero, from: tv).y + tv.textContainerOrigin.y
        let current = Doc.lineIndex(starts, tv.selectedRange().location)
        let font = numberFont
        let diagSev = d.diagLines(in: chars)
        let pal = Style.pal(effectiveAppearance)
        let fx = ruleThickness - Gutter.foldW
        var line = Doc.lineIndex(starts, chars.location)
        while line < starts.count && starts[line] <= NSMaxRange(chars) {
            if !d.folds.isEmpty, let f = d.foldHiding(starts[line]) { line = Doc.lineIndex(starts, NSMaxRange(f)) + 1; continue } // folded away
            let r: NSRect
            if starts[line] >= ns.length {
                r = lm.extraLineFragmentRect // empty last line
                if r.height == 0 { break }
            } else {
                r = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: starts[line]), effectiveRange: nil)
            }
            let y = r.minY + origin
            let label = NSAttributedString(string: String(line + 1), attributes: [
                .font: font, .foregroundColor: line == current ? pal.lineNoActive : pal.lineNo,
            ])
            let s = label.size()
            label.draw(at: NSPoint(x: fx - 14 - s.width, y: y + (r.height - s.height) / 2))
            let bar = NSRect(x: fx - 6, y: y, width: 3, height: d.lineHeight(line, first: r))
            if let sev = diagSev[line] { // diagnostic dot, left of the number
                pal.severity(sev).setFill()
                NSBezierPath(ovalIn: NSRect(x: 7, y: y + (r.height - 6) / 2, width: 6, height: 6)).fill()
            }
            if d.marks.added.contains(line) { pal.gitAdd.setFill(); bar.fill() }
            if d.marks.modified.contains(line) { pal.gitMod.setFill(); bar.fill() }
            if d.marks.deleted.contains(line) {
                pal.gitDel.setFill()
                let t = NSBezierPath()
                t.move(to: NSPoint(x: fx - 7, y: y - 4))
                t.line(to: NSPoint(x: fx - 1, y: y))
                t.line(to: NSPoint(x: fx - 7, y: y + 4))
                t.fill()
            }
            let folded = d.fold(onLine: line) != nil
            if folded || (hovering && d.foldable(line)) { drawArrow(folded, x: fx + Gutter.foldW / 2 - 1, midY: y + r.height / 2, pal) }
            line += 1
        }
    }
}

extension Doc {
    /// Height of a whole line from its first row: more than one row when word wrap broke it.
    func lineHeight(_ line: Int, first: NSRect) -> CGFloat {
        let s = starts, len = ns.length
        guard Prefs.wordWrap, line < s.count, s[line] < len, let lm = textView.layoutManager else { return first.height }
        let last = (line + 1 < s.count ? s[line + 1] : len) - 1 // the newline sits on the last row
        guard last > s[line] else { return first.height }
        return lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: last), effectiveRange: nil).maxY - first.minY
    }
}

/// "\r\n" is one Character in Swift, so match it too (CRLF files).
func hashLines(_ s: String) -> [Int] {
    s.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).map { $0.hashValue }
}

/// Compare git's copy (a) with the editor text (b), both as line hashes.
func lineDiff(_ a: [Int], _ b: [Int]) -> LineMarks {
    var p = 0
    while p < a.count && p < b.count && a[p] == b[p] { p += 1 }
    var s = 0
    while s < a.count - p && s < b.count - p && a[a.count - 1 - s] == b[b.count - 1 - s] { s += 1 }
    let A = Array(a[p..<(a.count - s)]), B = Array(b[p..<(b.count - s)])
    var marks = LineMarks()
    guard !A.isEmpty || !B.isEmpty else { return marks }
    // ponytail: too many changes to diff cheaply -> mark the whole changed block as modified
    let matches = myersMatches(A, B, maxD: 1000) ?? []
    var ai = 0, bi = 0
    for (ma, mb) in matches + [(A.count, B.count)] {
        let del = ma - ai, ins = mb - bi
        if ins > 0 && del > 0 { marks.modified.insert(integersIn: (p + bi)..<(p + mb)) }
        else if ins > 0 { marks.added.insert(integersIn: (p + bi)..<(p + mb)) }
        else if del > 0 { marks.deleted.insert(min(p + bi, b.count - 1)) } // lines cut from the end mark the last line
        ai = ma + 1
        bi = mb + 1
    }
    return marks
}

/// Changed blocks: git's lines (a) and the editor's lines (b) that replace them. An empty cur range is a deletion before that line.
func lineHunks(_ a: [Int], _ b: [Int]) -> [(base: Range<Int>, cur: Range<Int>)] {
    var p = 0
    while p < a.count && p < b.count && a[p] == b[p] { p += 1 }
    var s = 0
    while s < a.count - p && s < b.count - p && a[a.count - 1 - s] == b[b.count - 1 - s] { s += 1 }
    let A = Array(a[p..<(a.count - s)]), B = Array(b[p..<(b.count - s)])
    guard !A.isEmpty || !B.isEmpty else { return [] }
    guard let matches = myersMatches(A, B, maxD: 1000) else { return [(p..<(a.count - s), p..<(b.count - s))] } // too many changes: one block
    var out: [(Range<Int>, Range<Int>)] = [], ai = 0, bi = 0
    for (ma, mb) in matches + [(A.count, B.count)] {
        if ma > ai || mb > bi { out.append(((p + ai)..<(p + ma), (p + bi)..<(p + mb))) }
        ai = ma + 1
        bi = mb + 1
    }
    return out
}

/// Myers diff: the matching (aIndex, bIndex) pairs, or nil if more than maxD edits.
func myersMatches(_ a: [Int], _ b: [Int], maxD: Int) -> [(Int, Int)]? {
    let n = a.count, m = b.count
    if n == 0 || m == 0 { return [] }
    let dMax = min(n + m, maxD), off = dMax + 1
    var v = [Int](repeating: 0, count: 2 * dMax + 3)
    var trace: [[Int]] = []
    for d in 0...dMax {
        trace.append(v)
        var k = -d
        while k <= d {
            var x = (k == -d || (k != d && v[off + k - 1] < v[off + k + 1])) ? v[off + k + 1] : v[off + k - 1] + 1
            var y = x - k
            while x < n && y < m && a[x] == b[y] { x += 1; y += 1 }
            v[off + k] = x
            if x >= n && y >= m {
                var out: [(Int, Int)] = []
                var cx = n, cy = m
                for dd in stride(from: d, to: 0, by: -1) {
                    let vv = trace[dd], kk = cx - cy
                    let pk = (kk == -dd || (kk != dd && vv[off + kk - 1] < vv[off + kk + 1])) ? kk + 1 : kk - 1
                    let px = vv[off + pk], py = px - pk
                    while cx > px && cy > py { out.append((cx - 1, cy - 1)); cx -= 1; cy -= 1 }
                    cx = px
                    cy = py
                }
                while cx > 0 && cy > 0 { out.append((cx - 1, cy - 1)); cx -= 1; cy -= 1 }
                return out.reversed()
            }
            k += 2
        }
    }
    return nil
}
