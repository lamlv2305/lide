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
    let url: URL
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
    private var startsCache: (edits: Int, starts: [Int])?
    var base: [Int]? // line hashes of git's staged copy; nil = not in git
    var baseLines: [String]? // and its lines, to revert a change
    var gutterMenu: ((Int) -> NSMenu?)? // a click on a change bar at this line
    var marks = LineMarks()
    var gutter: Gutter?
    var placed = false // shown at least once
    var loaded = true // false while the rest of a big file is still streaming in
    var large = false // over 8 MB: no LSP, later no tree-sitter
    var cancelled = false // closed while loading
    private(set) var loading = false // slices are appending: edit side effects off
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
    /// ponytail: a block comment or raw string that starts above the window is colored wrong until LSP tokens land.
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
        let g = Gutter(doc: self)
        gutter = g
        scroll.hasVerticalRuler = true
        scroll.verticalRulerView = g
        scroll.rulersVisible = true

        let tv = textView
        tv.isRichText = false
        tv.allowsUndo = true
        tv.usesFindBar = false // the editor's own FindBar (EditorUI.swift) handles Cmd-F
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
        guard mask.contains(.editedCharacters), !loading else { return }
        let ns = ts.mutableString
        updateStarts(ns, range, delta)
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

/// Opening big files: the first chunk is decoded by open(), the rest streams in slices.
extension Doc {
    static var maxFile = 512 << 20 // var so tests can lower it
    static let largeBytes = 8 << 20, firstChunk = 256 << 10, slice = 512 << 10

    /// Length of the part of `d` that can be shown now: up to the last newline (always a UTF-8 boundary).
    /// With no newline, everything except an unfinished UTF-8 sequence at the end.
    static func cutEnd(_ d: Data) -> Int {
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            var i = b.count
            while i > 0 { if b[i - 1] == 10 { return i }; i -= 1 }
            var j = b.count - 1, back = 0
            while j >= 0 && b[j] & 0xC0 == 0x80 && back < 3 { j -= 1; back += 1 }
            if j >= 0 {
                let need = b[j] >= 0xF0 ? 4 : b[j] >= 0xE0 ? 3 : b[j] >= 0xC0 ? 2 : 1
                if b.count - j < need { return j }
            }
            return b.count
        }
    }

    /// Decode into a real NSString (no Swift bridge). Invalid UTF-8 becomes U+FFFD and valid is false.
    static func decode(_ data: Data) -> (text: NSString, valid: Bool) {
        data.withUnsafeBytes { b in
            guard b.count > 0 else { return ("", true) }
            if let s = NSString(bytes: b.baseAddress!, length: b.count, encoding: String.Encoding.utf8.rawValue) { return (s, true) }
            return (NSString(string: String(decoding: b, as: UTF8.self)), false)
        }
    }

    /// Line starts (absolute, UTF-16) and widest column of one slice. `col` carries a line across slices.
    static func scan(_ s: NSString, base: Int, tab: Int, col: inout Int) -> (starts: [Int], widest: Int) {
        var out: [Int] = [], widest = 0
        var buf = [unichar](repeating: 0, count: 65536)
        var done = 0
        while done < s.length {
            let len = min(buf.count, s.length - done)
            s.getCharacters(&buf, range: NSRange(location: done, length: len))
            for i in 0..<len {
                switch buf[i] {
                case 10: widest = max(widest, col); col = 0; out.append(base + done + i + 1)
                case 9: col += tab - col % tab
                case 0..<0x80: col += 1
                default: col += 2
                }
            }
            done += len
        }
        return (out, max(widest, col))
    }

    /// Not valid UTF-8: the text on screen is not the file, so it must never be saved.
    func markInvalid() { markReadOnly("not valid UTF-8") }

    /// The text on screen is not (all of) the file: show it, never edit it, never save it. The first reason stays.
    func markReadOnly(_ why: String) {
        if readOnlyReason == nil { readOnlyReason = why }
        textView.isEditable = false
    }

    /// Append the rest of the file one slice at a time, one in flight, read with plain reads (no mmap: a file that
    /// shrinks mid-load just ends early). `carry` is what the first chunk read past its last newline.
    /// The view is read-only until done.
    /// ponytail: a line cut by the first chunk without a newline starts the width count at 0.
    func stream(_ fh: FileHandle, carry first: Data, readSoFar: Int, done: @escaping () -> Void) {
        loaded = false
        loading = true
        textView.isEditable = false
        _ = starts // make sure the cache exists, slices extend it
        let q = DispatchQueue(label: "lide.load", qos: .userInitiated)
        var carry = first, base = textView.textStorage!.length, col = 0, total = readSoFar
        let tab = Prefs.tabSize
        func finish() {
            try? fh.close()
            loading = false
            textView.isEditable = readOnlyReason == nil
            loaded = true
            done()
        }
        func next() {
            q.async {
                var more = Data(), failed = false, capped = false
                do { more = try fh.read(upToCount: Doc.slice) ?? Data() } catch { failed = true }
                total += more.count
                if total > Doc.maxFile { more = Data(more.prefix(max(0, more.count - (total - Doc.maxFile)))); capped = true } // a file that grew past the cap
                let buf = carry + more
                let eof = more.isEmpty || failed || capped
                let end = eof ? buf.count : Doc.cutEnd(buf)
                let piece = Data(buf.prefix(end))
                carry = Data(buf.suffix(from: buf.startIndex + end))
                let (s, valid) = Doc.decode(piece)
                let (offs, w) = Doc.scan(s, base: base, tab: tab, col: &col)
                base += s.length
                DispatchQueue.main.async { [self] in
                    guard !cancelled else { try? fh.close(); return }
                    if !valid { markInvalid() }
                    if failed { markReadOnly("cut short by a read error") }
                    if capped { markReadOnly("larger than \(Doc.maxFile >> 20) MB, only the start is shown") }
                    if s.length > 0 {
                        let ts = textView.textStorage!
                        ts.beginEditing()
                        ts.append(NSAttributedString(string: s as String, attributes: baseAttrs))
                        ts.endEditing()
                        startsCache?.starts.append(contentsOf: offs)
                        if w > widestLine { widestLine = w; fitWidth() }
                        gutter?.updateThickness()
                    }
                    if eof { finish() } else { next() }
                }
            }
        }
        next()
    }
}

final class EditorArea: NSObject, NSTextViewDelegate {
    let view = NSView()
    let tabBar = TabBar()
    let findBar = FindBar()
    let crumbs = Breadcrumbs()
    let host = NSView() // holds the shown tab's view
    private(set) var docs: [Doc] = []
    var gitState: (URL) -> GitState? = { _ in nil }
    var onSaved: () -> Void = {}
    /// Fired on selection change, doc switch, diagnostics change and LSP status change (t6b shows it in the status bar).
    var onStatus: ((StatusInfo) -> Void)?
    var onShowServers: () -> Void = {} // Settings, Language Servers page
    private(set) var current: Doc?
    let ui = EditorUIState() // find, hover and completion state (EditorUI.swift)
    let watcher = DiskWatcher() // reloads files other programs change (Session.swift)
    var onTabs: () -> Void = {} // tabs opened, closed or switched: the session is saved
    var problems: [URL: [LSPDiagnostic]] = [:] // every file's latest diagnostics, for the problems list
    var findHeight: NSLayoutConstraint!
    private var crumbsHeight: NSLayoutConstraint!

    override init() {
        super.init()
        findBar.isHidden = true
        host.clipsToBounds = true // the gutter's edge line draws past the scroll view, into the tab bar
        for v in [tabBar, crumbs, findBar, host] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }
        findHeight = findBar.heightAnchor.constraint(equalToConstant: 0)
        crumbsHeight = crumbs.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: view.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: Style.tabH),
            crumbs.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            crumbs.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            crumbs.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            crumbsHeight,
            findBar.topAnchor.constraint(equalTo: crumbs.bottomAnchor),
            findBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            findHeight,
            host.topAnchor.constraint(equalTo: findBar.bottomAnchor),
            host.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        tabBar.onSelect = { [weak self] i in if let self, i < self.docs.count { self.show(self.docs[i]) } }
        tabBar.onClose = { [weak self] i in if let self, i < self.docs.count { self.close(self.docs[i]) } }
        LSPHub.shared.onTokens = { [weak self] d in self?.paint(d) }
        crumbs.onOpen = { [weak self] u in self?.open(u) }
        wireUI()
    }

    /// show: false opens the tab without switching to it (session restore).
    @discardableResult
    func open(_ url: URL, show: Bool = true) -> Doc? {
        if let d = docs.first(where: { $0.url == url }) { if show { self.show(d) }; return d }
        let t0 = Date()
        let opened = DiskWrite.openRegular(url)
        guard case .success(let (fh, stamp)) = opened else {
            if case .failure(let err) = opened { alert(err.message(url.lastPathComponent)) }
            return nil
        }
        if let v = Viewer.make(url) { // a picture, not text: no load, syntax, server or git bars
            try? fh.close()
            let d = Doc(url: url, text: "")
            d.viewer = v
            d.markReadOnly("an image")
            d.onDisk = stamp
            docs.append(d)
            if show { self.show(d) } else { updateTabs() }
            return d
        }
        let size = stamp.size
        // first chunk now (the rest streams in). Plain reads, not mmap: a file that changes while loading cannot crash us.
        let head: Data
        do { head = try fh.read(upToCount: Doc.firstChunk) ?? Data() } catch {
            alert("Can't read \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
        let whole = head.count < Doc.firstChunk
        let firstEnd = whole ? head.count : Doc.cutEnd(head)
        let (text, valid) = Doc.decode(Data(head.prefix(firstEnd)))
        trace("  read \(firstEnd) bytes", since: t0)
        let t1 = Date()
        let d = Doc(url: url, text: text as String)
        d.large = size > Doc.largeBytes
        // each gutter widening mid-load cost ~60 ms on main (100 MB file): size it for the whole file now
        if !whole, firstEnd > 0 { d.expectedLines = Int(Double(d.starts.count) * Double(size) / Double(firstEnd) * 1.1); d.gutter?.updateThickness() }
        d.onDisk = stamp
        d.textView.setSelectedRange(NSRange(location: 0, length: 0)) // open at the top, not after the text that was set
        d.textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        d.hasBOM = head.starts(with: [0xEF, 0xBB, 0xBF])
        if let nl = head.firstIndex(of: 10), nl > head.startIndex { d.crlf = head[nl - 1] == 13 }
        if !valid { d.markInvalid() }
        trace("  Doc init", since: t1)
        d.textView.delegate = self
        wire(d)
        d.onScroll = { [weak self, weak d] in
            guard let self, let d else { return }
            if (d.isLarge || d.syntax.ts != nil) && !d.viewportInside(d.painted) { self.paint(d) }
            if d === self.current { self.paintMatches(d) }
            if !d.viewportInside(d.tokenRange) { // new LSP tokens for the new window, once scrolling settles
                d.scrollWork?.cancel()
                let w = DispatchWorkItem { [weak d] in if let d { d.lsp?.refreshTokens(d) } }
                d.scrollWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
            }
        }
        docs.append(d)
        watchDisk()
        let t2 = Date()
        if show { self.show(d) } else { updateTabs() }
        trace("  show", since: t2)
        if !whole { d.quickSyntax() } // colors for the first screen now; the full parse comes when the load is done
        paint(d)
        if whole {
            try? fh.close()
            finishLoad(d)
        } else {
            d.stream(fh, carry: Data(head.suffix(from: head.startIndex + firstEnd)), readSoFar: head.count) { [weak self, weak d] in if let self, let d { self.finishLoad(d) } }
        }
        return d
    }

    /// Everything that must not run on half a file: LSP open, git bars, the full paint.
    private func finishLoad(_ d: Doc) {
        if let why = d.readOnlyReason, d === current { alert("\(d.url.lastPathComponent) is \(why), so it is open read-only and will not be saved.") } // not for background opens: no modal per file
        let t0 = Date()
        if d.hasGrammar { d.startSyntax { [weak self, weak d] in if let self, let d { self.paint(d) } } } else { paint(d) }
        trace("  finishLoad syntax start", since: t0)
        let t1 = Date()
        if !d.large && d.readOnlyReason == nil && !Bench.active { LSPHub.shared.attach(d) }
        loadBase(d)
        trace("  finishLoad attach+base", since: t1)
    }

    // MARK: git change bars

    /// Fetch git's staged copy in the background, then diff. Files over 1 MB get no bars.
    func loadBase(_ d: Doc) {
        let url = d.url
        guard d.loaded, d.textView.textStorage!.length <= 1_000_000 else { return }
        DispatchQueue.global(qos: .utility).async {
            let text = GitStatus.stagedText(url)
            let hashes = text.map(hashLines)
            let lines = text.map { $0.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).map(String.init) }
            DispatchQueue.main.async {
                d.base = hashes
                d.baseLines = lines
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
    /// While the file still streams in the line table is short, so the jump waits for the load.
    func select(line: Int, col: Int, len: Int) {
        guard let d = current else { return }
        whenLoaded(d) { [weak d] in
            guard let d else { return }
            let starts = d.starts, length = d.ns.length
            let loc = min(starts[min(max(line - 1, 0), starts.count - 1)] + col, length)
            let r = NSRange(location: loc, length: min(len, length - loc))
            d.textView.setSelectedRange(r)
            d.textView.scrollRangeToVisible(r)
            d.textView.showFindIndicator(for: r)
        }
    }

    func textViewDidChangeSelection(_ n: Notification) {
        guard let d = doc(n.object) else { return }
        d.gutter?.needsDisplay = true
        selectionChanged(d)
    }

    func show(_ d: Doc) {
        if current !== d { closePopups() }
        host.subviews.forEach { $0.removeFromSuperview() }
        if let v = d.viewer {
            v.frame = host.bounds
            v.autoresizingMask = [.width, .height]
            host.addSubview(v)
            ((v as? NSScrollView)?.documentView)?.frame = NSRect(origin: .zero, size: (v as! NSScrollView).contentSize)
            current = d
            v.window?.makeFirstResponder(v)
            updateTabs()
            docShown(d)
            return
        }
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
            if d.textView.selectedRange().location > 0 { d.textView.scrollRangeToVisible(d.textView.selectedRange()) } // a restored caret
        }
        current = d
        d.textView.window?.makeFirstResponder(d.textView)
        updateTabs()
        docShown(d)
    }

    /// The palette changed without an appearance change. Syntax colors are fixed temporary attributes, so repaint them:
    /// the lines around the screen now, the rest when scrolled to (painted is reset, onScroll compares it).
    func themeChanged() {
        for d in docs {
            let tv = d.textView
            tv.backgroundColor = Theme.background
            tv.insertionPointColor = Theme.text
            tv.selectedTextAttributes = [.backgroundColor: Theme.selection]
            d.scroll.backgroundColor = Theme.background
            d.painted = NSRange(location: 0, length: 0)
            paint(d)
            d.gutter?.needsDisplay = true
            tv.needsDisplay = true
        }
        closePopups()
        if let d = current { paintMatches(d) }
    }

    /// Colors for md, json, yaml (regex). Whole file, or for large files only the lines around the screen.
    /// The regex runs off the main thread when the range is big; colors are applied on main.
    /// Languages with a grammar go through paintSyntax.
    func paint(_ d: Doc) {
        if d.lang?.pack.ts != nil { paintSyntax(d); return }
        guard let ts = d.textView.textStorage else { return }
        let t0 = Date()
        let range = d.isLarge ? d.paintWindow() : NSRange(location: 0, length: ts.length)
        let text = d.ns.substring(with: range)
        let version = d.version, lang = d.lang
        let apply = { [weak d] (spans: [(NSRange, NSColor)]) in
            guard let d, d.version == version, NSMaxRange(range) <= ts.length else { return } // stale: a newer paint follows
            // temporary attributes: no edit notifications, no undo entries, text storage stays untouched
            guard let lm = d.textView.layoutManager else { return }
            lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            for (r, c) in spans { lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: NSRange(location: r.location + range.location, length: r.length)) }
            for (r, t) in d.tokens where r.location >= range.location && NSMaxRange(r) <= NSMaxRange(range) {
                if let c = Theme.token(t) { lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: r) }
            }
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

    /// Tree-sitter colors, on main: the lines around the screen, or after an edit only the changed lines in view.
    /// LSP semantic tokens go on top. Not ready yet (first parse running) or large file: plain text.
    private func paintSyntax(_ d: Doc) {
        guard let t = d.syntax.ts ?? d.syntax.quick, let lm = d.textView.layoutManager else { return }
        let t0 = Date()
        let length = d.textView.textStorage!.length
        let ranges: [NSRange]
        if d.syntax.repaint.isEmpty {
            let w = d.paintWindow(margin: d.syntax.ts == nil ? 0 : 3000) // quick parse: just the screen, a wider repaint costs a stall while the file loads
            d.painted = w
            ranges = [w]
        } else {
            ranges = d.takeRepaint()
        }
        let pal = Style.pal(d.textView.effectiveAppearance)
        var cache: [String: NSColor] = [:]
        for r in ranges {
            lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: r)
            for (cr, name) in t.highlight(r) where NSMaxRange(cr) <= length {
                let c = cache[name] ?? pal.color(for: name)
                cache[name] = c
                lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: cr)
            }
            for (tr, tt) in d.tokens where tr.location >= r.location && NSMaxRange(tr) <= NSMaxRange(r) {
                if let c = captureForToken(tt).flatMap(pal.known) { lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: tr) }
            }
        }
        trace("  syntax paint \(ranges.map(\.length)) of \(length) chars", since: t0)
    }

    // MARK: text view delegate

    func textDidChange(_ n: Notification) {
        guard let d = doc(n.object) else { return }
        d.version += 1
        d.editedAt = Date()
        if !d.dirty { d.dirty = true; updateTabs() }
        d.gutter?.needsDisplay = true
        if Prefs.indentGuides { d.textView.setNeedsDisplay(d.textView.visibleRect) } // guides on nearby blank lines depend on this line
        let length = d.textView.textStorage!.length
        textChanged(d)
        if length <= 100_000 { diffMarks(d) } // cheap: diff now (off main), no wait
        if d.lang?.pack.ts != nil { paint(d) } // tree-sitter already reparsed in didProcessEditing: recolor the changed lines now
        d.pending?.cancel()
        let work = DispatchWorkItem { [weak self, weak d] in
            guard let self, let d else { return }
            if d.lang?.pack.ts == nil || !d.syntax.repaint.isEmpty { self.paint(d) }
            d.lsp?.refreshTokens(d) // edits already went to the server one by one; this only asks for new colors
            d.gutter?.updateThickness()
            if length > 100_000 && length <= 1_000_000 { self.diffMarks(d) }
        }
        d.pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { doc(view)?.undo }

    // Enter keeps the indent of the current line. Tab / Shift-Tab shift a column selection or whole lines.
    func textView(_ tv: NSTextView, doCommandBy sel: Selector) -> Bool {
        let tab = #selector(NSResponder.insertTab(_:)), backtab = #selector(NSResponder.insertBacktab(_:))
        if sel == tab || sel == backtab, let d = doc(tv),
           indentBlock(tv, unit: d.usesTabs ? "\t" : String(repeating: " ", count: d.indentStep), out: sel == backtab) { return true }
        if sel == #selector(NSResponder.insertTab(_:)), let d = doc(tv), !d.usesTabs { // spaces up to the next indent stop
            let s = d.ns, r = tv.selectedRange()
            let col = Indent.column(s, from: s.lineRange(for: NSRange(location: r.location, length: 0)).location, to: r.location, tab: Prefs.tabSize)
            tv.insertText(String(repeating: " ", count: d.indentStep - col % d.indentStep), replacementRange: r)
            return true
        }
        guard sel == #selector(NSResponder.insertNewline(_:)) else { return false }
        let s = tv.textStorage!.mutableString
        if let et = tv as? EditorTextView, et.multi { // each new line keeps the indent of its own line
            et.insertAtEach(et.ranges.map { r in
                let line = s.lineRange(for: NSRange(location: r.location, length: 0))
                return "\n" + String(s.substring(with: NSRange(location: line.location, length: r.location - line.location)).prefix { $0 == " " || $0 == "\t" })
            })
            return true
        }
        let r = tv.selectedRange()
        let line = s.lineRange(for: NSRange(location: r.location, length: 0))
        let head = s.substring(with: NSRange(location: line.location, length: r.location - line.location))
        tv.insertText("\n" + String(head.prefix { $0 == " " || $0 == "\t" }), replacementRange: r)
        return true
    }

    func doc(_ obj: Any?) -> Doc? { docs.first { $0.textView === obj as AnyObject } }

    // MARK: tabs

    func updateTabs() {
        let names = docs.map { $0.url.lastPathComponent }
        tabBar.tabs = docs.enumerated().map { i, d in
            var name = names[i]
            if names.filter({ $0 == name }).count > 1 { name = d.url.deletingLastPathComponent().lastPathComponent + "/" + name }
            if d.readOnlyReason != nil { name += " (read-only)" }
            return TabItem(title: name, dirty: d.dirty, icon: Icons.icon(for: d.url, isDir: false, expanded: false))
        }
        tabBar.active = docs.firstIndex { $0 === current } ?? -1
        crumbs.url = current?.url
        crumbsHeight.constant = current == nil ? 0 : Breadcrumbs.height
        onTabs()
    }

    enum CloseWhich: Int { case this, others, right, all }

    func tabMenu(_ d: Doc) -> NSMenu {
        let m = NSMenu()
        for (title, which) in [("Close", CloseWhich.this), ("Close Others", .others), ("Close to the Right", .right), ("Close All", .all)] {
            let item = NSMenuItem(title: title, action: #selector(tabMenuPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = which.rawValue
            item.representedObject = d
            m.addItem(item)
        }
        return m
    }

    @objc private func tabMenuPicked(_ item: NSMenuItem) {
        guard let d = item.representedObject as? Doc, let which = CloseWhich(rawValue: item.tag) else { return }
        closeTabs(which, of: d)
    }

    /// Unsaved tabs still ask; Cancel stops closing the rest.
    func closeTabs(_ which: CloseWhich, of d: Doc) {
        guard let i = docs.firstIndex(where: { $0 === d }) else { return }
        let list: [Doc]
        switch which {
        case .this: list = [d]
        case .others: list = docs.filter { $0 !== d }
        case .right: list = Array(docs[(i + 1)...])
        case .all: list = docs
        }
        for x in list where !close(x) { return }
    }


    func cycle(_ step: Int) {
        guard let c = current, let i = docs.firstIndex(where: { $0 === c }) else { return }
        show(docs[(i + step + docs.count) % docs.count])
    }

    // MARK: save / close

    @discardableResult
    private func save(_ d: Doc) -> Bool {
        guard d.loaded else { alert("\(d.url.lastPathComponent) is still loading."); return false }
        if let why = d.readOnlyReason { alert("\(d.url.lastPathComponent) is read-only: \(why). Saving would change the file's bytes."); return false }
        if !d.large { // trailing spaces are a line break in markdown: never trimmed there
            let edits = LineEdit.cleanup(d.ns, trim: Prefs.trimTrailingWhitespace && d.lang != .md, finalNewline: Prefs.insertFinalNewline, eol: d.crlf ? "\r\n" : "\n")
            let sel = d.textView.selectedRange()
            if !edits.isEmpty, applyEdits(d.textView, edits) {
                let a = mapOffset(sel.location, edits, before: true) // the final line break goes after a caret at the end
                d.textView.setSelectedRange(NSRange(location: a, length: max(0, mapOffset(NSMaxRange(sel), edits, before: true) - a)))
            }
        }
        // write through a symlink to the real file, and never over a file that changed on disk since we read it, unless the user says so
        let target = d.url.resolvingSymlinksInPath()
        let now = DiskWrite.stamp(target.path)
        if let was = d.onDisk, let now, now.changed(from: was) {
            let name = d.url.lastPathComponent
            guard DiskWrite.confirm("\(name) changed on disk since you opened it. Overwrite it with the text in the editor?") else { return false }
        }
        do {
            var data = d.hasBOM ? Data([0xEF, 0xBB, 0xBF]) : Data()
            data.append(contentsOf: (d.ns as String).utf8)
            try DiskWrite.writeAtomically(data, to: target, mode: now?.mode)
            d.onDisk = DiskWrite.stamp(target.path)
            d.dirty = false
            updateTabs()
            onSaved()
            return true
        } catch {
            alert("Save failed: \(error.localizedDescription)")
            return false
        }
    }

    /// With format on save, formats first; a server that takes over 2 s does not hold the save.
    func saveCurrent() {
        guard let c = current else { return }
        guard Prefs.formatOnSave, canFormat(c) else { save(c); return }
        var saved = false
        let once = { [weak self, weak c] in
            guard !saved, let self, let c else { return }
            saved = true
            self.save(c)
        }
        formatDocument(c, then: once)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: once)
    }
    func applyFont() { docs.forEach { $0.applyFont() }; emitStatus() } // tab size and indent shown in the status bar
    func closeCurrent() { if let c = current { close(c) } }

    @discardableResult
    func close(_ d: Doc) -> Bool {
        if d.dirty {
            let a = NSAlert()
            a.messageText = "Save changes to \(d.url.lastPathComponent)?"
            a.addButton(withTitle: "Save")
            a.addButton(withTitle: "Cancel")
            a.addButton(withTitle: "Don't Save")
            switch a.runModal() {
            case .alertFirstButtonReturn: if !save(d) { return false }
            case .alertSecondButtonReturn: return false
            default: break
            }
        }
        guard let i = docs.firstIndex(where: { $0 === d }) else { return true }
        d.cancelled = true
        if d === current { closePopups() }
        LSPHub.shared.closed(d)
        docs.remove(at: i)
        watchDisk()
        if d === current {
            current = nil
            host.subviews.forEach { $0.removeFromSuperview() }
            if !docs.isEmpty { show(docs[min(i, docs.count - 1)]); return true }
        }
        updateTabs()
        return true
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
