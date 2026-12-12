import AppKit

enum Lang {
    case go, js, jsx, ts, tsx, md, yaml

    init?(_ url: URL) {
        switch url.pathExtension.lowercased() {
        case "go": self = .go
        case "js", "mjs", "cjs": self = .js
        case "jsx": self = .jsx
        case "ts", "mts", "cts": self = .ts
        case "tsx": self = .tsx
        case "md", "markdown": self = .md
        case "yaml", "yml": self = .yaml
        default: return nil
        }
    }

    var lspId: String {
        switch self {
        case .go: "go"
        case .js: "javascript"
        case .jsx: "javascriptreact"
        case .ts: "typescript"
        case .tsx: "typescriptreact"
        case .md: "markdown"
        case .yaml: "yaml"
        }
    }

    var server: (cmd: String, args: [String])? {
        switch self {
        case .go: ("gopls", [])
        case .md: nil
        case .yaml: ("yaml-language-server", ["--stdio"])
        default: ("typescript-language-server", ["--stdio"])
        }
    }
}

/// Editor font, saved across launches. Defaults match VS Code on macOS: Menlo 12, line height 1.5x, tab 4.
enum Prefs {
    static let defaultFont = NSFont(name: "Menlo", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .regular)

    static var wordWrap: Bool {
        get { UserDefaults.standard.bool(forKey: "wordWrap") }
        set { UserDefaults.standard.set(newValue, forKey: "wordWrap") }
    }

    static var tabSize: Int {
        get { let v = UserDefaults.standard.integer(forKey: "tabSize"); return v > 0 ? v : 4 }
        set { UserDefaults.standard.set(newValue, forKey: "tabSize") }
    }

    /// Line height as a multiple of the font size.
    static var lineHeight: Double {
        get { let v = UserDefaults.standard.double(forKey: "lineHeight"); return v > 0 ? v : 1.5 }
        set { UserDefaults.standard.set(newValue, forKey: "lineHeight") }
    }

    static var font: NSFont {
        get {
            let d = UserDefaults.standard
            let size = d.double(forKey: "fontSize")
            return NSFont(name: d.string(forKey: "fontName") ?? defaultFont.fontName, size: size > 0 ? size : defaultFont.pointSize) ?? defaultFont
        }
        set {
            UserDefaults.standard.set(newValue.fontName, forKey: "fontName")
            UserDefaults.standard.set(Double(newValue.pointSize), forKey: "fontSize")
        }
    }
}

final class Doc: NSObject, NSTextStorageDelegate {
    let url: URL
    let lang: Lang?
    let scroll: NSScrollView
    let textView: NSTextView
    let undo = UndoManager() // one undo history per file, not per window
    var version = 1
    var dirty = false
    var tokens: [(NSRange, String)] = [] // latest LSP semantic tokens
    weak var lsp: LSPClient?
    var pending: DispatchWorkItem?
    var painted = NSRange(location: 0, length: 0) // last range colored
    var tokenRange = NSRange(location: 0, length: 0) // range the last LSP tokens cover
    var tokensVersion = 0 // text version the tokens were computed for
    var scrollWork: DispatchWorkItem?
    private var edits = 0 // bumps on every text change
    private var startsCache: (edits: Int, starts: [Int])?
    var base: [Int]? // line hashes of git's staged copy; nil = not in git
    var marks = LineMarks()
    var gutter: Gutter?
    var placed = false // shown at least once
    var editedAt = Date() // for --trace
    var barsLatency = -1.0 // seconds from the last edit to its bars, for tests

    /// Line start offsets for the current text. Kept up to date in place on each edit.
    var starts: [Int] {
        if let c = startsCache, c.edits == edits { return c.starts }
        let s = lineStarts(textView.string)
        startsCache = (edits, s)
        return s
    }

    /// Index of the line containing offset.
    static func lineIndex(_ starts: [Int], _ offset: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi { let mid = (lo + hi + 1) / 2; if starts[mid] <= offset { lo = mid } else { hi = mid - 1 } }
        return lo
    }

    /// First index whose value is > x.
    private static func upperBound(_ a: [Int], _ x: Int) -> Int {
        var lo = 0, hi = a.count
        while lo < hi { let mid = (lo + hi) / 2; if a[mid] <= x { lo = mid + 1 } else { hi = mid } }
        return lo
    }

    /// Update cached line starts for one edit instead of rescanning the file.
    private func updateStarts(_ ns: NSString, _ range: NSRange, _ delta: Int) {
        defer { edits += 1 }
        guard var s = startsCache?.starts, startsCache?.edits == edits else { return }
        let oldEnd = NSMaxRange(range) - delta
        let lo = Doc.upperBound(s, range.location), hi = Doc.upperBound(s, oldEnd)
        var mid: [Int] = []
        if range.length > 0 {
            var buf = [unichar](repeating: 0, count: range.length)
            ns.getCharacters(&buf, range: range)
            for (i, c) in buf.enumerated() where c == 10 { mid.append(range.location + i + 1) }
        }
        s.replaceSubrange(lo..<hi, with: mid)
        marks.edit(lines: lo..<hi, becomes: mid.count) // bars follow their lines until the next diff
        for i in (lo + mid.count)..<s.count { s[i] += delta }
        startsCache = (edits + 1, s)
    }

    /// LSP position (line, UTF-16 column) for a character offset.
    func position(_ offset: Int) -> [String: Int] {
        let ls = starts
        var lo = 0, hi = ls.count - 1
        while lo < hi { let mid = (lo + hi + 1) / 2; if ls[mid] <= offset { lo = mid } else { hi = mid - 1 } }
        return ["line": lo, "character": offset - ls[lo]]
    }
    var onScroll: () -> Void = {}

    /// Above this, only the lines on screen (plus a margin) get colored, and again on scroll.
    /// ponytail: a block comment or raw string that starts above the window is colored wrong until LSP tokens land.
    static let largeFile = 300_000
    var isLarge: Bool { (textView.string as NSString).length > Doc.largeFile }

    /// Characters on screen. Non-contiguous layout only lays out this part.
    var visibleChars: NSRange {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return NSRange(location: 0, length: 0) }
        var rect = textView.visibleRect
        rect.origin.x -= textView.textContainerOrigin.x
        rect.origin.y -= textView.textContainerOrigin.y
        return lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rect, in: tc), actualGlyphRange: nil)
    }

    /// Visible lines plus about 20k chars each side, snapped to whole lines.
    func paintWindow() -> NSRange {
        let ns = textView.string as NSString
        let v = visibleChars
        let lo = max(0, v.location - 20_000), hi = min(ns.length, NSMaxRange(v) + 20_000)
        return ns.lineRange(for: NSRange(location: lo, length: hi - lo))
    }

    func viewportInside(_ r: NSRange) -> Bool {
        let v = visibleChars
        return v.location >= r.location && NSMaxRange(v) <= NSMaxRange(r)
    }

    init(url: URL, text: String) {
        self.url = url
        lang = Lang(url)
        // TextKit 1 with non-contiguous layout: TextKit 2 took 18 s to insert a line at the top of an 11 MB file
        // and 13 s to scroll to its end; TextKit 1 takes under 30 ms for both.
        scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        textView = NSTextView(usingTextLayoutManager: false)
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.isVerticallyResizable = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = textView
        super.init()
        let g = Gutter(doc: self)
        gutter = g
        scroll.hasVerticalRuler = true
        scroll.verticalRulerView = g
        scroll.rulersVisible = true

        let tv = textView
        tv.isRichText = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.usesFontPanel = false // the font panel talks to AppDelegate, which applies it to every tab
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.backgroundColor = Theme.background
        tv.insertionPointColor = Theme.text
        tv.selectedTextAttributes = [.backgroundColor: Theme.selection]
        scroll.backgroundColor = Theme.background
        // No line wrap, without isHorizontallyResizable: that lays out the whole file to find
        // the widest line (1.8 s for 1 MB). Instead the view gets a fixed width from the longest line.
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
        tv.autoresizingMask = [.height]
        scroll.hasHorizontalScroller = true
        scroll.contentView.postsFrameChangedNotifications = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(fitWidth), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        tv.string = text
        applyFont() // also measures the widest line
        tv.textStorage!.delegate = self
    }

    func applyFont() {
        let font = Prefs.font, tab = Prefs.tabSize
        if tab != widestTab {
            let ns = textView.string as NSString
            widestTab = tab
            widestLine = Doc.widestLine(ns, in: NSRange(location: 0, length: ns.length), tab: tab)
        }
        let lineHeight = (font.pointSize * Prefs.lineHeight).rounded()
        let para = NSMutableParagraphStyle()
        para.tabStops = []
        para.defaultTabInterval = CGFloat(tab) * ("m" as NSString).size(withAttributes: [.font: font]).width
        para.minimumLineHeight = lineHeight
        para.maximumLineHeight = lineHeight
        // center glyphs in the taller line, like VS Code
        let offset = ((lineHeight - (font.ascender - font.descender)) / 2).rounded()
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para, .baselineOffset: offset]
        textView.defaultParagraphStyle = para
        textView.typingAttributes = attrs.merging([.foregroundColor: Theme.text]) { a, _ in a }
        let ts = textView.textStorage!
        ts.addAttributes(attrs, range: NSRange(location: 0, length: ts.length))
        if let gutter { gutter.updateThickness(); gutter.needsDisplay = true } else { fitWidth() }
    }

    /// Widest line in columns: a tab counts `tab` columns, non-ASCII 2 (wide enough for CJK).
    static func widestLine(_ s: NSString, in range: NSRange, tab: Int) -> Int {
        var widest = 0, cur = 0
        let n = range.length
        var buf = [unichar](repeating: 0, count: min(n, 65536))
        var done = 0
        while done < n {
            let len = min(buf.count, n - done)
            s.getCharacters(&buf, range: NSRange(location: range.location + done, length: len))
            for i in 0..<len {
                switch buf[i] {
                case 10: widest = max(widest, cur); cur = 0
                case 9: cur += tab
                case 0..<0x80: cur += 1
                default: cur += 2
                }
            }
            done += len
        }
        return max(widest, cur)
    }

    var widestLine = 0
    private var widestTab = 0 // tab size widestLine was measured with

    @objc private func scrolled() { onScroll(); gutter?.needsDisplay = true }

    @objc func fitWidth() {
        let font = Prefs.font
        let cw = ("m" as NSString).size(withAttributes: [.font: font]).width
        let clip = scroll.contentView
        let wrap = Prefs.wordWrap
        if scroll.hasHorizontalScroller == wrap { scroll.hasHorizontalScroller = !wrap }
        // the gutter floats over the clip view and shows up as a left inset
        let fill = scroll.contentSize.width - clip.contentInsets.left
        let w = wrap ? fill : max(CGFloat(widestLine + 2) * cw + 2 * textView.textContainerInset.width, fill)
        if abs(textView.frame.width - w) > 0.5 { textView.frame.size.width = w }
        let fixed = clip.constrainBoundsRect(clip.bounds).origin
        if fixed != clip.bounds.origin { clip.setBoundsOrigin(fixed) }
    }

    // Keep old LSP tokens lined up with the text while the server catches up, so colors don't flicker.
    func textStorage(_ ts: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters) else { return }
        updateStarts(ts.string as NSString, range, delta)
        // grow the view if the edited lines got wider (never shrinks; ponytail: fine for an editor session)
        let w = Doc.widestLine(ts.string as NSString, in: (ts.string as NSString).lineRange(for: range), tab: widestTab)
        if w > widestLine { widestLine = w; DispatchQueue.main.async { self.fitWidth() } }
        let start = range.location, oldEnd = NSMaxRange(range) - delta
        tokens = tokens.compactMap { r, t in
            if NSMaxRange(r) <= start { return (r, t) }
            if r.location >= oldEnd { return (NSRange(location: r.location + delta, length: r.length), t) }
            return nil
        }
    }
}

/// Tab / Shift-Tab: shift a column selection (Option-drag) or every selected line. False: let Tab insert as usual.
func indentBlock(_ tv: NSTextView, out: Bool) -> Bool {
    var ranges = tv.selectedRanges.map(\.rangeValue)
    let s = tv.string as NSString
    let width = Prefs.tabSize
    let unit = s.hasPrefix("\t") || s.range(of: "\n\t").location != NSNotFound ? "\t" : String(repeating: " ", count: width)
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

final class EditorArea: NSObject, NSTextViewDelegate {
    let view = NSView()
    private let tabBar = NSStackView()
    private let host = NSView()
    private(set) var docs: [Doc] = []
    var gitState: (URL) -> GitState? = { _ in nil }
    var onSaved: () -> Void = {}
    private(set) var current: Doc?

    override init() {
        super.init()
        tabBar.orientation = .horizontal
        tabBar.spacing = 1
        tabBar.alignment = .centerY
        tabBar.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        host.clipsToBounds = true // the gutter's edge line draws past the scroll view, into the tab bar
        for v in [tabBar, host] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: view.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: 30),
            host.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            host.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        LSPHub.shared.onTokens = { [weak self] d in self?.paint(d) }
    }

    func open(_ url: URL) {
        if let d = docs.first(where: { $0.url == url }) { show(d); return }
        let t0 = Date()
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            alert("Can't open \(url.lastPathComponent): not a UTF-8 text file.")
            return
        }
        trace("  read \((text as NSString).length) chars", since: t0)
        let t1 = Date()
        let d = Doc(url: url, text: text)
        trace("  Doc init", since: t1)
        d.textView.delegate = self
        d.onScroll = { [weak self, weak d] in
            guard let self, let d else { return }
            if d.isLarge && !d.viewportInside(d.painted) { self.paint(d) }
            if !d.viewportInside(d.tokenRange) { // new LSP tokens for the new window, once scrolling settles
                d.scrollWork?.cancel()
                let w = DispatchWorkItem { [weak d] in if let d { d.lsp?.refreshTokens(d) } }
                d.scrollWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
            }
        }
        docs.append(d)
        let t2 = Date()
        show(d)
        trace("  show", since: t2)
        paint(d)
        LSPHub.shared.attach(d)
        loadBase(d)
    }

    // MARK: git change bars

    /// Fetch git's staged copy in the background, then diff. Files over 1 MB get no bars.
    func loadBase(_ d: Doc) {
        let url = d.url
        guard (d.textView.string as NSString).length <= 1_000_000 else { return }
        DispatchQueue.global(qos: .utility).async {
            let text = GitStatus.stagedText(url)
            let hashes = text.map(hashLines)
            DispatchQueue.main.async {
                d.base = hashes
                self.diffMarks(d)
            }
        }
    }

    func reloadBases() { docs.forEach(loadBase) }

    func diffMarks(_ d: Doc) {
        guard let base = d.base else {
            if d.marks != LineMarks() { d.marks = LineMarks(); d.gutter?.needsDisplay = true }
            return
        }
        let text = d.textView.string, version = d.version
        DispatchQueue.global(qos: .userInitiated).async {
            let m = lineDiff(base, hashLines(text))
            DispatchQueue.main.async {
                guard d.version == version else { return }
                d.barsLatency = Date().timeIntervalSince(d.editedAt)
                d.marks = m
                d.gutter?.needsDisplay = true
            }
        }
    }

    /// Select line/col/len (1-based line, UTF-16 col) in the current doc. rg read the disk, so clamp to the buffer.
    func select(line: Int, col: Int, len: Int) {
        guard let d = current else { return }
        let starts = d.starts, length = (d.textView.string as NSString).length
        let loc = min(starts[min(max(line - 1, 0), starts.count - 1)] + col, length)
        let r = NSRange(location: loc, length: min(len, length - loc))
        d.textView.setSelectedRange(r)
        d.textView.scrollRangeToVisible(r)
        d.textView.showFindIndicator(for: r)
    }

    func textViewDidChangeSelection(_ n: Notification) { doc(n.object)?.gutter?.needsDisplay = true }

    private func show(_ d: Doc) {
        host.subviews.forEach { $0.removeFromSuperview() }
        d.scroll.frame = host.bounds
        d.scroll.autoresizingMask = [.width, .height]
        host.addSubview(d.scroll)
        d.fitWidth()
        if !d.placed { // first show: start at the left edge, next to the gutter
            d.placed = true
            d.scroll.tile()
            let clip = d.scroll.contentView
            clip.scroll(to: NSPoint(x: -clip.contentInsets.left, y: clip.bounds.origin.y))
            d.scroll.reflectScrolledClipView(clip)
        }
        current = d
        d.textView.window?.makeFirstResponder(d.textView)
        updateTabs()
    }

    /// Color the whole file, or for large files only the lines around the screen.
    /// The regex runs off the main thread when the range is big; colors are applied on main.
    func paint(_ d: Doc) {
        guard let ts = d.textView.textStorage else { return }
        let t0 = Date()
        let range = d.isLarge ? d.paintWindow() : NSRange(location: 0, length: ts.length)
        let text = (ts.string as NSString).substring(with: range)
        let version = d.version, lang = d.lang
        let apply = { [weak d] (spans: [(NSRange, NSColor)]) in
            guard let d, d.version == version, NSMaxRange(range) <= ts.length else { return } // stale: a newer paint follows
            ts.beginEditing()
            ts.addAttribute(.foregroundColor, value: Theme.text, range: range)
            for (r, c) in spans { ts.addAttribute(.foregroundColor, value: c, range: NSRange(location: r.location + range.location, length: r.length)) }
            for (r, t) in d.tokens where r.location >= range.location && NSMaxRange(r) <= NSMaxRange(range) {
                if let c = Theme.token(t) { ts.addAttribute(.foregroundColor, value: c, range: r) }
            }
            ts.endEditing()
            d.painted = range
            trace("  paint \(range.length) of \(ts.length) chars", since: t0)
        }
        if range.length < 50_000 { // small: do it now, no flash of plain text
            apply(lang.map { Highlighter.spans(text, $0) } ?? [])
        } else {
            DispatchQueue.global(qos: .userInitiated).async {
                let spans = lang.map { Highlighter.spans(text, $0) } ?? []
                DispatchQueue.main.async { apply(spans) }
            }
        }
    }

    // MARK: text view delegate

    func textDidChange(_ n: Notification) {
        guard let d = doc(n.object) else { return }
        d.version += 1
        d.editedAt = Date()
        if !d.dirty { d.dirty = true; updateTabs() }
        d.gutter?.needsDisplay = true
        let length = (d.textView.string as NSString).length
        if length <= 100_000 { diffMarks(d) } // cheap: diff now (off main), no wait
        d.pending?.cancel()
        let work = DispatchWorkItem { [weak self, weak d] in
            guard let self, let d else { return }
            self.paint(d)
            LSPHub.shared.changed(d)
            d.gutter?.updateThickness()
            if length > 100_000 && length <= 1_000_000 { self.diffMarks(d) }
        }
        d.pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { doc(view)?.undo }

    // Enter keeps the indent of the current line. Tab / Shift-Tab shift a column selection or whole lines.
    func textView(_ tv: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertTab(_:)) || sel == #selector(NSResponder.insertBacktab(_:)) {
            return indentBlock(tv, out: sel == #selector(NSResponder.insertBacktab(_:)))
        }
        guard sel == #selector(NSResponder.insertNewline(_:)) else { return false }
        let s = tv.string as NSString
        let r = tv.selectedRange()
        let line = s.lineRange(for: NSRange(location: r.location, length: 0))
        let head = s.substring(with: NSRange(location: line.location, length: r.location - line.location))
        tv.insertText("\n" + String(head.prefix { $0 == " " || $0 == "\t" }), replacementRange: r)
        return true
    }

    private func doc(_ obj: Any?) -> Doc? { docs.first { $0.textView === obj as AnyObject } }

    // MARK: tabs

    func updateTabs() {
        tabBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let names = docs.map { $0.url.lastPathComponent }
        for (i, d) in docs.enumerated() {
            var name = names[i]
            if names.filter({ $0 == name }).count > 1 { name = d.url.deletingLastPathComponent().lastPathComponent + "/" + name }
            let title = NSButton(title: "", target: self, action: #selector(tabClicked(_:)))
            let close = NSButton(title: "×", target: self, action: #selector(tabClose(_:)))
            for b in [title, close] { b.isBordered = false; b.tag = i }
            let font = d === current ? NSFont.boldSystemFont(ofSize: NSFont.systemFontSize) : NSFont.systemFont(ofSize: NSFont.systemFontSize)
            title.attributedTitle = NSAttributedString(string: (d.dirty ? "● " : "") + name,
                                                       attributes: [.font: font, .foregroundColor: gitState(d.url)?.color ?? NSColor.labelColor])
            let tab = NSStackView(views: [title, close])
            tab.spacing = 4
            tab.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 6)
            tab.wantsLayer = true
            tab.layer?.cornerRadius = 5
            tab.layer?.backgroundColor = d === current ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor : nil
            tabBar.addArrangedSubview(tab)
        }
    }

    @objc private func tabClicked(_ b: NSButton) { show(docs[b.tag]) }
    @objc private func tabClose(_ b: NSButton) { close(docs[b.tag]) }

    func cycle(_ step: Int) {
        guard let c = current, let i = docs.firstIndex(where: { $0 === c }) else { return }
        show(docs[(i + step + docs.count) % docs.count])
    }

    // MARK: save / close

    @discardableResult
    private func save(_ d: Doc) -> Bool {
        do {
            try d.textView.string.write(to: d.url, atomically: true, encoding: .utf8)
            d.dirty = false
            updateTabs()
            onSaved()
            return true
        } catch {
            alert("Save failed: \(error.localizedDescription)")
            return false
        }
    }

    func saveCurrent() { if let c = current { save(c) } }
    func applyFont() { docs.forEach { $0.applyFont() } }
    func closeCurrent() { if let c = current { close(c) } }

    private func close(_ d: Doc) {
        if d.dirty {
            let a = NSAlert()
            a.messageText = "Save changes to \(d.url.lastPathComponent)?"
            a.addButton(withTitle: "Save")
            a.addButton(withTitle: "Cancel")
            a.addButton(withTitle: "Don't Save")
            switch a.runModal() {
            case .alertFirstButtonReturn: if !save(d) { return }
            case .alertSecondButtonReturn: return
            default: break
            }
        }
        guard let i = docs.firstIndex(where: { $0 === d }) else { return }
        LSPHub.shared.closed(d)
        docs.remove(at: i)
        if d === current {
            current = nil
            host.subviews.forEach { $0.removeFromSuperview() }
            if !docs.isEmpty { show(docs[min(i, docs.count - 1)]); return }
        }
        updateTabs()
    }

    /// Returns false if the user cancelled.
    func confirmCloseAll() -> Bool {
        let dirty = docs.filter(\.dirty)
        if dirty.isEmpty { return true }
        let a = NSAlert()
        a.messageText = "Save changes to \(dirty.count) file(s)?"
        a.informativeText = dirty.map { $0.url.lastPathComponent }.joined(separator: ", ")
        a.addButton(withTitle: "Save All")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Discard")
        switch a.runModal() {
        case .alertFirstButtonReturn: return dirty.allSatisfy { save($0) }
        case .alertSecondButtonReturn: return false
        default:
            dirty.forEach { $0.dirty = false }
            return true
        }
    }
}
