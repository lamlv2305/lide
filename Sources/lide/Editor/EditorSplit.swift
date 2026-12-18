import AppKit

// Split Editor (Cmd-\): a second view on the right. It is a second layout manager and text view on the same text storage
// (TextKit 1), so both sides edit one file live, with one undo history. The right side shows the file it was opened with while
// the left side switches tabs: two files side by side, or one file in two places. Completion, hover and the find bar stay on the left.

final class SplitPane: NSObject {
    let doc: Doc
    let view = PaneView()
    let scroll = OverlayScrollView()
    let textView: EditorTextView
    let gutter: Gutter
    var painted = NSRange(location: 0, length: 0)
    var onScroll: () -> Void = {}
    var closer: (() -> Void)? // the header's close button

    init(_ d: Doc, delegate: NSTextViewDelegate) {
        doc = d
        let lm = NSLayoutManager()
        lm.allowsNonContiguousLayout = true
        lm.delegate = d // folds hide on both sides
        d.textView.textStorage!.addLayoutManager(lm)
        let tc = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        tc.widthTracksTextView = true
        lm.addTextContainer(tc)
        textView = EditorTextView(frame: .zero, textContainer: tc)
        gutter = Gutter(doc: d, scroll: scroll, client: textView)
        super.init()
        let tv = textView, main = d.textView
        tv.doc = d
        tv.isRichText = false
        tv.allowsUndo = true
        tv.usesFindBar = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.usesFontPanel = false
        tv.textContainerInset = main.textContainerInset
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.autoresizingMask = [.height]
        tv.delegate = delegate
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.documentView = tv
        scroll.hasVerticalRuler = true
        scroll.verticalRulerView = gutter
        scroll.rulersVisible = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        view.addSubview(scroll)
        view.addSubview(view.title)
        view.close.target = self
        view.close.action = #selector(closeTapped)
        refresh()
    }

    @objc private func closeTapped() { closer?() }
    @objc private func scrolled() { gutter.needsDisplay = true; onScroll() }

    /// Font, tab stops and theme from the file's own view.
    func refresh() {
        let main = doc.textView
        textView.defaultParagraphStyle = main.defaultParagraphStyle
        textView.typingAttributes = doc.baseAttrs
        textView.backgroundColor = Theme.background
        textView.insertionPointColor = Theme.text
        textView.selectedTextAttributes = [.backgroundColor: Theme.selection]
        scroll.backgroundColor = Theme.background
        view.title.stringValue = doc.url.lastPathComponent
        gutter.updateThickness()
        fit()
        view.needsDisplay = true
        textView.needsDisplay = true
    }

    /// As wide as the file's own view (its longest line), at least the visible width.
    func fit() {
        let clip = scroll.contentView
        let w = Prefs.wordWrap ? clip.frame.width - clip.contentInsets.left : max(doc.textView.frame.width, clip.frame.width - clip.contentInsets.left)
        if abs(textView.frame.width - w) > 0.5 { textView.frame.size.width = w }
    }

    func detach() {
        NotificationCenter.default.removeObserver(self)
        if let lm = textView.layoutManager { doc.textView.textStorage?.removeLayoutManager(lm) }
        view.removeFromSuperview()
    }
}

/// The right side: a header with the file's name and a close button, a 1px border on the left.
final class PaneView: NSView {
    let title = NSTextField(labelWithString: "")
    let close = NSButton(title: "✕", target: nil, action: nil)
    static let headerH: CGFloat = 24
    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingMiddle
        close.isBordered = false
        close.font = .systemFont(ofSize: 11)
        addSubview(close)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let h = PaneView.headerH
        title.frame = NSRect(x: 10, y: (h - 16) / 2, width: max(0, bounds.width - 44), height: 16)
        close.frame = NSRect(x: bounds.width - 28, y: 2, width: 22, height: h - 4)
        subviews.first { $0 is NSScrollView }?.frame = NSRect(x: 1, y: h, width: max(0, bounds.width - 1), height: max(0, bounds.height - h))
    }
    override func draw(_ dirty: NSRect) {
        let p = Style.pal(effectiveAppearance)
        p.bar.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: PaneView.headerH).fill()
        p.border.setFill(); NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        title.textColor = p.text
        close.contentTintColor = p.muted
    }
}

extension EditorArea {
    /// The file whose view has the keyboard: the split's when its text has focus, else the current tab. Save and Format use it.
    var focused: Doc? {
        if let p = splitPane, p.textView.window?.firstResponder === p.textView { return p.doc }
        return current
    }

    /// Cmd-\: open the right side with the current file; with it open, show the current file there, or close it when it already does.
    func toggleSplit() {
        guard let d = current, d.viewer == nil else { closeSplit(); return }
        if splitPane?.doc === d { closeSplit(); return }
        closeSplit()
        let p = SplitPane(d, delegate: self)
        p.closer = { [weak self] in self?.closeSplit() }
        p.gutter.onFold = { [weak self, weak d] line in if let self, let d { self.toggleFold(d, line: line) } }
        p.onScroll = { [weak self, weak p] in
            guard let self, let p else { return }
            if !self.paneViewportInside(p, p.painted) { self.paintPane() }
        }
        splitPane = p
        show(d)
        p.textView.setSelectedRange(d.textView.selectedRange())
        p.textView.scrollRangeToVisible(d.textView.selectedRange())
        paintPane()
    }

    func closeSplit() {
        guard let p = splitPane else { return }
        splitPane = nil
        p.detach()
        if let d = current { show(d) }
    }

    /// The shown tab's view on the left half, the split on the right half; both keep their share when the window resizes.
    func layoutSplit(_ main: NSView) {
        guard let p = splitPane else { return }
        let b = host.bounds, half = (b.width / 2).rounded()
        main.frame = NSRect(x: 0, y: 0, width: half, height: b.height)
        main.autoresizingMask = [.width, .height, .maxXMargin]
        p.view.frame = NSRect(x: half, y: 0, width: b.width - half, height: b.height)
        p.view.autoresizingMask = [.width, .height, .minXMargin]
        host.addSubview(p.view)
        p.view.needsLayout = true
        p.refresh()
    }

    private func paneVisible(_ p: SplitPane) -> NSRange {
        guard let lm = p.textView.layoutManager, let tc = p.textView.textContainer else { return NSRange(location: 0, length: 0) }
        var r = p.textView.visibleRect
        r.origin.y -= p.textView.textContainerOrigin.y
        return lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: r, in: tc), actualGlyphRange: nil)
    }

    private func paneViewportInside(_ p: SplitPane, _ r: NSRange) -> Bool {
        let v = paneVisible(p)
        return v.location >= r.location && NSMaxRange(v) <= NSMaxRange(r)
    }

    /// Colors and diagnostics for the lines around the right side's screen, from the file's tree (or regex colors), tokens and marks.
    func paintPane() {
        guard let p = splitPane, let lm = p.textView.layoutManager, let main = p.doc.textView.layoutManager else { return }
        let d = p.doc, ns = d.ns, len = ns.length
        p.fit()
        let v = paneVisible(p)
        var w = ns.lineRange(for: NSIntersectionRange(NSRange(location: max(0, v.location - 3000), length: v.length + 6000), NSRange(location: 0, length: len)))
        let pal = Style.pal(p.textView.effectiveAppearance)
        lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: w)
        lm.removeTemporaryAttribute(.lideDiag, forCharacterRange: w)
        if let t = d.syntax.ts ?? d.syntax.quick {
            for (cr, name) in t.highlight(w) where NSMaxRange(cr) <= len { lm.addTemporaryAttribute(.foregroundColor, value: pal.color(for: name), forCharacterRange: cr) }
            for (tr, tt) in d.tokens where tr.location >= w.location && NSMaxRange(tr) <= NSMaxRange(w) {
                if let c = captureForToken(tt).flatMap(pal.known) { lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: tr) }
            }
        } else if let lang = d.lang, d.lang?.pack.ts == nil {
            let s = EditorArea.blockStart(ns, before: w.location, lang: lang)
            w = NSRange(location: s, length: NSMaxRange(w) - s)
            for (r, c) in Highlighter.spans(ns.substring(with: w), lang) { lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: NSRange(location: r.location + w.location, length: r.length)) }
            for (tr, tt) in d.tokens where tr.location >= w.location && NSMaxRange(tr) <= NSMaxRange(w) {
                if let c = Theme.token(tt) { lm.addTemporaryAttribute(.foregroundColor, value: c, forCharacterRange: tr) }
            }
        }
        var i = w.location
        while i < NSMaxRange(w) { // diagnostics: the same marks as the file's own view
            var run = NSRange(location: 0, length: 0)
            if let m = main.temporaryAttribute(.lideDiag, atCharacterIndex: i, longestEffectiveRange: &run, in: w) { lm.addTemporaryAttribute(.lideDiag, value: m, forCharacterRange: run) }
            i = max(NSMaxRange(run), i + 1)
        }
        p.painted = w
        p.gutter.needsDisplay = true
        p.textView.needsDisplay = true
    }
}
