import AppKit

/// Editor font, saved across launches. Defaults match VS Code on macOS: Menlo 12, line height 1.5x, tab 4.
enum Prefs {
    static let defaultFont = NSFont(name: "Menlo", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .regular)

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
    var url: URL // changes once: an untitled tab saved for the first time
    var untitled = false // Cmd-N tab, not on disk yet: save asks where (saveDir: where the panel starts)
    var saveDir: URL?
    var lang: Lang? // from the extension; the status bar can change it (EditorArea.setLanguage)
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
    private(set) var edits = 0 // bumps on every text change
    var startsCache: (edits: Int, starts: [Int])?
    var base: [Int]? // line hashes of git's staged copy; nil = not in git
    var baseLines: [String]? // and its lines, to revert a change
    var gutterMenu: ((Int) -> NSMenu?)? // a click on a change bar at this line
    var marks = LineMarks()
    var gutter: Gutter?
    weak var map: Minimap? // the minimap, while this doc is the one shown
    var placed = false // shown at least once
    var loaded = true // false while the rest of a big file is still streaming in
    var large = false // over 8 MB: no LSP, later no tree-sitter
    var cancelled = false // closed while loading
    var loading = false // slices are appending: edit side effects off
    var hasBOM = false // the file began with a UTF-8 byte order mark: decoding drops it, save writes it back
    var crlf = false // the first line break in the file is \r\n: typed and pasted text gets \r\n too
    var indentOverride: (tabs: Bool, step: Int)? // picked in the status bar; beats detection and settings
    var expectedLines = 0 // streamed files: line count guessed from the first chunk, so the gutter is wide enough at once
    var readOnlyReason: String? // not valid UTF-8, read error, over the size cap: shown, never edited or saved
    var viewer: NSView? // an image or PDF: shown instead of the text view
    var onDisk: DiskStamp? // size and mtime when the file was opened (or last saved): save asks if the disk moved on
    var diskAsked: DiskStamp? // a change on disk the user chose to ignore: not asked again
    let syntax = SyntaxState()
    var diagCounts = (errors: 0, warnings: 0) // from the last diagnostics the server published
    var folds: [NSRange] = [] // folded text, sorted (Folding.swift)
    var outerFolds: [NSRange] = [] // the folds no other fold holds: what is hidden, for binary search
    var hasHints = false // some inlay hint gap may be in the text (InlayHints.swift); shared by both views of a split
    /// Tests and benches: called with every edit exactly like the LSP client is (range in new text, length change, new text of the range).
    var editHook: ((NSRange, Int, String) -> Void)?
    var editedAt = Date() // for --trace
    var barsLatency = -1.0 // seconds from the last edit to its bars, for tests

    /// The text as an NSString without the Swift String bridge (that one copies).
    var ns: NSString { textView.textStorage!.mutableString }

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
        guard startsCache?.edits == edits, var s = startsCache?.starts else { return }
        startsCache = nil // drop the cache's reference, or the edit below copies the whole array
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
    /// The regex languages start the window at a block comment or fence that opened above it (EditorArea.blockStart).
    static let largeFile = 300_000
    var isLarge: Bool { textView.textStorage!.length > Doc.largeFile }

    /// Characters on screen. Non-contiguous layout only lays out this part.
    var visibleChars: NSRange {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return NSRange(location: 0, length: 0) }
        var rect = textView.visibleRect
        rect.origin.x -= textView.textContainerOrigin.x
        rect.origin.y -= textView.textContainerOrigin.y
        return lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rect, in: tc), actualGlyphRange: nil)
    }

    /// Visible lines plus about 20k chars each side, snapped to whole lines.
    func paintWindow(margin: Int = 20_000) -> NSRange {
        let ns = self.ns
        let v = visibleChars
        let lo = max(0, v.location - margin), hi = min(ns.length, NSMaxRange(v) + margin)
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
        scroll = OverlayScrollView()
        scroll.hasVerticalScroller = true
        textView = EditorTextView(usingTextLayoutManager: false)
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.isVerticallyResizable = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = textView
        super.init()
        (textView as? EditorTextView)?.doc = self
        textView.layoutManager?.delegate = self // folding hides glyphs
        let g = Gutter(doc: self)
        gutter = g
        scroll.hasVerticalRuler = true
        scroll.verticalRulerView = g
        scroll.rulersVisible = true

        let tv = textView
        tv.isRichText = false
        tv.allowsUndo = true
        tv.usesFindBar = false // the editor's own FindBar (EditorFind.swift) handles Cmd-F
        tv.isIncrementalSearchingEnabled = false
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
        widthTab = Prefs.tabSize
        widestLine = Doc.widestLine(text as NSString, in: NSRange(location: 0, length: (text as NSString).length), tab: widthTab)
        applyFont()
        tv.textStorage!.delegate = self
    }

    func applyFont() {
        let font = Prefs.font
        let lineHeight = (font.pointSize * Prefs.lineHeight).rounded()
        charWidth = ("m" as NSString).size(withAttributes: [.font: font]).width
        if widthTab != Prefs.tabSize { // tab width changes line widths
            widthTab = Prefs.tabSize
            let ns = self.ns
            widestLine = Doc.widestLine(ns, in: NSRange(location: 0, length: ns.length), tab: widthTab)
        }
        let det = Prefs.detectIndentation ? Indent.detect(textView.string as NSString, tab: Prefs.tabSize) : nil
        let dflt = lang?.pack.indent // what the language says when the file shows no indentation
        usesTabs = indentOverride?.tabs ?? det?.tabs ?? dflt.map { $0 == 0 } ?? !Prefs.insertSpaces
        indentStep = usesTabs ? Prefs.tabSize : indentOverride?.step ?? det?.step ?? dflt ?? Prefs.tabSize
        let para = NSMutableParagraphStyle()
        para.tabStops = []
        para.defaultTabInterval = CGFloat(Prefs.tabSize) * charWidth
        para.minimumLineHeight = lineHeight
        para.maximumLineHeight = lineHeight
        // center glyphs in the taller line, like VS Code
        let offset = ((lineHeight - (font.ascender - font.descender)) / 2).rounded()
        // the base color lives in the text; highlight colors are temporary attributes on top (see paint)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para, .baselineOffset: offset, .foregroundColor: Theme.text]
        baseAttrs = attrs
        textView.defaultParagraphStyle = para
        textView.typingAttributes = attrs
        let ts = textView.textStorage!
        ts.addAttributes(attrs, range: NSRange(location: 0, length: ts.length))
        if let gutter { gutter.updateThickness(); gutter.needsDisplay = true } else { fitWidth() }
        textView.needsDisplay = true // guides
        map?.redrawAll() // tab size, font
    }

    var baseAttrs: [NSAttributedString.Key: Any] = [:]
    var charWidth: CGFloat = 7
    var usesTabs = true
    var indentStep = 4 // columns per indent level, for guides and the Tab key
    private var widthTab = 0 // tab size widestLine was measured with

    /// Widest line in columns: tab jumps to the next stop, non-ASCII counts 2 (wide enough for CJK).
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
                case 9: cur += tab - cur % tab
                case 0..<0x80: cur += 1
                default: cur += 2
                }
            }
            done += len
        }
        return max(widest, cur)
    }

    var widestLine = 0

    @objc private func scrolled() { onScroll(); gutter?.needsDisplay = true; map?.scrolled(self) }

    @objc func fitWidth() {
        let font = Prefs.font
        let cw = ("m" as NSString).size(withAttributes: [.font: font]).width
        let clip = scroll.contentView
        let wrap = Prefs.wordWrap
        if scroll.hasHorizontalScroller == wrap { scroll.hasHorizontalScroller = !wrap }
        // the gutter floats over the clip view and shows up as a left inset
        let fill = clip.frame.width - clip.contentInsets.left // the clip, not the scroll view: the minimap takes the right side
        let hints = (textView as? EditorTextView)?.hintRoom ?? 0
        let w = wrap ? fill : max(CGFloat(widestLine + 2) * cw + 2 * textView.textContainerInset.width + hints, fill)
        if abs(textView.frame.width - w) > 0.5 { textView.frame.size.width = w }
        let fixed = clip.constrainBoundsRect(clip.bounds).origin
        if fixed != clip.bounds.origin { clip.setBoundsOrigin(fixed) }
    }

    // Keep old LSP tokens lined up with the text while the server catches up, so colors don't flicker.
    func textStorage(_ ts: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters), !loading else { return }
        let ns = ts.mutableString
        updateStarts(ns, range, delta)
        foldsEdited(range, delta: delta)
        map?.invalidate(self, range) // not per streamed chunk: the paint after the load redraws it
        // grow the view if the edited lines got wider (never shrinks; ponytail: fine for an editor session)
        let w = Doc.widestLine(ns, in: ns.lineRange(for: range), tab: widthTab)
        if w > widestLine { widestLine = w; DispatchQueue.main.async { self.fitWidth() } }
        let start = range.location, oldEnd = NSMaxRange(range) - delta
        tokens = tokens.compactMap { r, t in
            if NSMaxRange(r) <= start { return (r, t) }
            if r.location >= oldEnd { return (NSRange(location: r.location + delta, length: r.length), t) }
            return nil
        }
        syntaxEdited(range, delta: delta)
        if lsp != nil || editHook != nil { // once per edit, from here and nowhere else: the server's copy follows the text edit by edit
            let text = ns.substring(with: range)
            lsp?.edit(url: url, editedRange: range, delta: delta, text: text, version: version + 1)
            editHook?(range, delta, text)
        }
    }
}
