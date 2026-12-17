import AppKit

/// Code map right of the editor, as in VS Code: each line 2 pt tall, each column 1 pt wide, in the text's colors.
/// Only the lines that fit are read (at most maxCols chars each), so a huge or minified file costs the same as a small one.
/// A click or drag scrolls the editor there.
final class Minimap: NSView {
    weak var doc: Doc? { didSet { redrawAll() } }
    static let width: CGFloat = 90, lineH: CGFloat = 2, maxCols = 120
    /// The drawn lines live in this bitmap; a frame copies it and adds the screen box. The view is layer-backed,
    /// so AppKit redraws all of it for any dirty rect: only the bitmap's rows for changed lines are drawn again.
    private var cache: CGContext?
    private var cacheKey: (first: Int, lines: Int, size: CGSize, scale: CGFloat)?
    private var stale: ClosedRange<Int>? // lines whose bitmap rows are out of date
    private var drawn: (first: Int, lines: Int, y: CGFloat)? // what the map showed when last drawn, and the editor's scroll then
    private var dragFirst: Int? // the map's top line when the drag started: the map scrolls with the editor, the mapping must not

    override var isFlipped: Bool { true }

    override init(frame: NSRect) { super.init(frame: frame); clipsToBounds = true } // dirty rects can reach past the view (macOS 14)
    required init?(coder: NSCoder) { fatalError() }

    /// Colors, font or tab size changed: every line again.
    func redrawAll() { cache = nil; needsDisplay = true }

    /// Lines at the top and bottom of the editor's screen.
    func viewport(_ d: Doc) -> (top: Int, bottom: Int) {
        let tv = d.textView // laid out first, or non-contiguous layout guesses the lines on screen (4x too many before the first draw)
        tv.layoutManager?.ensureLayout(forBoundingRect: tv.visibleRect, in: tv.textContainer!)
        let v = d.visibleChars, s = d.starts
        return (Doc.lineIndex(s, v.location), Doc.lineIndex(s, NSMaxRange(v)))
    }

    /// The map's top line. A file taller than the map scrolls it in step with the editor: top of file at the top, end at the end.
    func firstLine(_ d: Doc, _ view: (top: Int, bottom: Int)? = nil) -> Int {
        let lines = d.starts.count, fit = Int(bounds.height / Minimap.lineH)
        guard lines > fit else { return 0 }
        let (top, bottom) = view ?? viewport(d)
        let maxTop = max(1, lines - (bottom - top + 1))
        return Int(Double(min(top, maxTop)) / Double(maxTop) * Double(lines - fit))
    }

    override func draw(_ dirty: NSRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.setFillColor(Theme.background.cgColor)
        cg.fill(bounds)
        guard let d = doc, bounds.width > 0, bounds.height > 0 else { return }
        let s = d.starts, lh = Minimap.lineH
        let (top, bottom) = viewport(d), first = firstLine(d, (top, bottom))
        drawn = (first, s.count, d.scroll.contentView.bounds.origin.y)
        let scale = window?.backingScaleFactor ?? 2, rowsFit = Int(bounds.height / lh) + 1
        if let k = cacheKey, cache != nil, k.first == first, k.lines == s.count, k.size == bounds.size, k.scale == scale {
            if let st = stale, max(st.lowerBound, first) <= min(st.upperBound, first + rowsFit) { // only the part on the map
                render(d, into: cache!, first: first, lines: max(st.lowerBound, first)...min(st.upperBound, first + rowsFit))
            }
        } else if let ctx = CGContext(data: nil, width: Int(bounds.width * scale), height: Int(bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) {
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1) // rows top-down, like this view
            ctx.setFillColor(Theme.background.cgColor) // below the last line too
            ctx.fill(CGRect(origin: .zero, size: bounds.size))
            cache = ctx
            cacheKey = (first, s.count, bounds.size, scale)
            render(d, into: ctx, first: first, lines: first...(first + rowsFit))
        }
        stale = nil
        if let img = cache?.makeImage() {
            NSImage(cgImage: img, size: bounds.size).draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        }
        cg.setFillColor(Theme.text.withAlphaComponent(0.1).cgColor) // the part on screen
        cg.fill(CGRect(x: 0, y: CGFloat(top - first) * lh, width: bounds.width, height: CGFloat(bottom - top + 1) * lh))
    }

    /// Clear and draw the bitmap rows of these lines.
    private func render(_ d: Doc, into cg: CGContext, first: Int, lines: ClosedRange<Int>) {
        guard let lm = d.textView.layoutManager else { return }
        let s = d.starts, ns = d.ns, lh = Minimap.lineH
        let last = min(s.count - 1, lines.upperBound)
        guard lines.lowerBound <= last else { return }
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setFillColor(Theme.background.cgColor)
        cg.fill(CGRect(x: 0, y: CGFloat(lines.lowerBound - first) * lh, width: bounds.width, height: CGFloat(last - lines.lowerBound + 1) * lh))
        cg.setAlpha(0.65)
        let tab = Prefs.tabSize, plain = Theme.text.cgColor
        var cgColors: [ObjectIdentifier: CGColor] = [:] // a few palette colors, converted once
        var buf = [unichar](repeating: 0, count: Minimap.maxCols)
        for line in lines.lowerBound...last {
            let start = s[line], end = line + 1 < s.count ? s[line + 1] : ns.length
            let n = min(end - start, Minimap.maxCols)
            guard n > 0 else { continue }
            ns.getCharacters(&buf, range: NSRange(location: start, length: n))
            let y = CGFloat(line - first) * lh
            var col = 0, runCol = -1, runColor = plain, color = plain, colorEnd = 0
            func flush(_ to: Int) {
                if runCol >= 0 { cg.setFillColor(runColor); cg.fill(CGRect(x: CGFloat(runCol) + 4, y: y, width: CGFloat(to - runCol), height: lh - 0.5)) }
                runCol = -1
            }
            for i in 0..<n {
                let c = buf[i]
                if c == 32 || c == 9 || c == 10 || c == 13 {
                    flush(col)
                    col += c == 9 ? tab - col % tab : 1
                    continue
                }
                if start + i >= colorEnd { // syntax colors are temporary attributes; lines not painted yet are plain
                    var r = NSRange()
                    if let ns = lm.temporaryAttribute(.foregroundColor, atCharacterIndex: start + i, effectiveRange: &r) as? NSColor {
                        let k = ObjectIdentifier(ns)
                        color = cgColors[k] ?? ns.cgColor
                        cgColors[k] = color
                    } else { color = plain }
                    colorEnd = max(NSMaxRange(r), start + i + 1)
                }
                if runCol >= 0 && color !== runColor { flush(col) }
                if runCol < 0 { runCol = col; runColor = color }
                col += 1
            }
            flush(col)
        }
    }

    /// The editor's clip moved. Typing posts this too (twice a key) with no vertical move: those don't redraw the map.
    /// A move that keeps the map's top line only moves the box: the bitmap is reused.
    func scrolled(_ d: Doc) {
        if drawn?.y != d.scroll.contentView.bounds.origin.y { needsDisplay = true }
    }

    /// Text in r changed (an edit, or new colors): its lines are drawn again. A changed line count redraws all (in draw).
    /// Safe inside an edit: no layout runs here.
    func invalidate(_ d: Doc, _ r: NSRange) {
        let s = d.starts
        let lo = Doc.lineIndex(s, r.location), hi = Doc.lineIndex(s, NSMaxRange(r))
        stale = stale.map { min($0.lowerBound, lo)...max($0.upperBound, hi) } ?? lo...hi
        needsDisplay = true
    }

    override func mouseDown(with e: NSEvent) {
        guard let d = doc else { return }
        dragFirst = firstLine(d)
        jump(toY: convert(e.locationInWindow, from: nil).y)
    }
    // ponytail: a drag maps from the map as it was at mouse-down, so one drag reaches about a screen's height of map lines; drag the box like VS Code if that is too short
    override func mouseDragged(with e: NSEvent) { jump(toY: convert(e.locationInWindow, from: nil).y) }
    override func mouseUp(with e: NSEvent) { dragFirst = nil }

    /// Scroll the editor so the line under y is in the middle of the screen.
    func jump(toY y: CGFloat) {
        guard let d = doc, let lm = d.textView.layoutManager else { return }
        let s = d.starts, (top, bottom) = viewport(d)
        let line = max(0, min(s.count - 1, (dragFirst ?? firstLine(d)) + Int(y / Minimap.lineH) - (bottom - top) / 2))
        let tv = d.textView, clip = d.scroll.contentView
        tv.scrollRangeToVisible(NSRange(location: s[line], length: 0)) // the view's height is a guess until there is layout down there: this fixes it
        let frag = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: min(s[line], max(0, d.ns.length - 1))), effectiveRange: nil)
        let to = NSRect(origin: NSPoint(x: clip.bounds.origin.x, y: frag.minY + tv.textContainerOrigin.y), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(to).origin)
        d.scroll.reflectScrolledClipView(clip)
    }
}

extension EditorArea {
    /// The map follows the shown tab; a picture or no tab hides it.
    func showMap(_ d: Doc?) {
        let text = d?.viewer == nil ? d : nil
        minimap.doc?.map = nil
        text?.map = minimap
        minimap.doc = text
        (minimap.superview as? OverlayScrollView)?.side = nil
        minimap.frame.size.width = Minimap.width
        (text?.scroll as? OverlayScrollView)?.side = minimap
        text?.fitWidth() // the text is narrower by the map
    }
}

func minimapSelfTest() {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lide-minimap-\(getpid())")
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let big = tmp.appendingPathComponent("a.go"), pic = tmp.appendingPathComponent("p.png")
    try? (0..<3000).map { "\tline\($0) := f(x, y)" }.joined(separator: "\n").write(to: big, atomically: true, encoding: .utf8)
    try? Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!.write(to: pic) // 1x1 PNG
    let e = EditorArea()
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    w.contentView = e.view
    e.view.layoutSubtreeIfNeeded() // laid out before the open, as in the app
    let d = e.open(big)!
    e.view.layoutSubtreeIfNeeded()
    let sv = d.scroll.verticalScroller!.frame, clipF = d.scroll.contentView.frame
    precondition(e.minimap.doc === d && e.minimap.frame.width == Minimap.width && d.map === e.minimap && e.minimap.superview === d.scroll
                 && abs(clipF.maxX - e.minimap.frame.minX) < 0.5 && abs(e.minimap.frame.maxX - d.scroll.bounds.maxX) < 0.5 && sv.maxX > e.minimap.frame.minX,
                 "map inside the editor, right of the text, scroller over its right edge: map \(e.minimap.frame) clip \(clipF) scroller \(sv)")
    precondition(e.minimap.firstLine(d) == 0, "top of the file: map at its top")
    // a click near the bottom of the map: the editor scrolls there, the map scrolls with it
    let y = e.minimap.bounds.height - 10
    e.minimap.jump(toY: y)
    let (top, bottom) = e.minimap.viewport(d)
    let want = Int(y / Minimap.lineH)
    precondition(top > 0 && abs((top + bottom) / 2 - want) <= 1, "clicked line \(want) in the middle of the screen: \(top)–\(bottom), view \(d.textView.visibleRect.height) pt")
    e.minimap.jump(toY: 1e6)
    precondition(e.minimap.viewport(d).bottom >= d.starts.count - 2 && e.minimap.firstLine(d) > 0, "end of file: map scrolled too: \(e.minimap.viewport(d)) of \(d.starts.count), map top \(e.minimap.firstLine(d)), clip \(d.scroll.contentView.bounds), text \(d.textView.frame)")
    let rep = e.minimap.bitmapImageRepForCachingDisplay(in: e.minimap.bounds)!
    e.minimap.cacheDisplay(in: e.minimap.bounds, to: rep)
    let bg = Theme.background.usingColorSpace(.deviceRGB)!
    let inked = (0..<min(200, rep.pixelsHigh)).contains { y in (0..<40).contains { x in
        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
        return abs(c.redComponent - bg.redComponent) + abs(c.greenComponent - bg.greenComponent) + abs(c.blueComponent - bg.blueComponent) > 0.1
    } }
    precondition(inked, "the map draws the text")
    // an edit inside one line: the cached map shows it
    func inkAt(col: Int, line: Int) -> Bool { // against column 82 of the same row (no text there; the screen box tints both)
        let r = e.minimap.bitmapImageRepForCachingDisplay(in: e.minimap.bounds)!
        e.minimap.cacheDisplay(in: e.minimap.bounds, to: r)
        let k = CGFloat(r.pixelsWide) / e.minimap.bounds.width
        let first = e.minimap.firstLine(d)
        let y = Int((CGFloat(line - first) * Minimap.lineH + 0.5) * k)
        guard let c = r.colorAt(x: Int((CGFloat(col) + 4.5) * k), y: y)?.usingColorSpace(.deviceRGB),
              let b = r.colorAt(x: Int(86.5 * k), y: y)?.usingColorSpace(.deviceRGB) else { return false }
        return abs(c.redComponent - b.redComponent) + abs(c.greenComponent - b.greenComponent) + abs(c.blueComponent - b.blueComponent) > 0.1
    }
    let mid = e.minimap.viewport(d).top + 3
    precondition(!inkAt(col: 60, line: mid), "nothing at column 60 yet")
    let eol = d.starts[mid + 1] - 1
    d.textView.setSelectedRange(NSRange(location: eol, length: 0)) // typing at the caret, as a user does
    d.textView.insertText(String(repeating: "z", count: 50), replacementRange: d.textView.selectedRange())
    precondition(inkAt(col: 60, line: mid), "the typed text shows on the map")
    d.dirty = false // closed below without a save prompt
    // a picture hides it; closing the last tab hides it
    e.open(pic)
    e.view.layoutSubtreeIfNeeded()
    precondition(e.minimap.doc == nil && e.minimap.superview == nil && d.map == nil && d.scroll.contentView.frame.width == d.scroll.bounds.width, "no map for a picture; the text gets its width back")
    e.show(d)
    precondition(e.minimap.doc === d, "back on the text file")
    for x in e.docs { _ = e.close(x) }
    e.view.layoutSubtreeIfNeeded()
    precondition(e.minimap.doc == nil && e.minimap.superview == nil, "no tabs: no map")
    print("minimap selftest ok")
}
