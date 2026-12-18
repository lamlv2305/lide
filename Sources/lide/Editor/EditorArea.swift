import AppKit

final class EditorArea: NSObject, NSTextViewDelegate {
    let view = NSView()
    let tabBar = TabBar()
    let findBar = FindBar()
    let crumbs = Breadcrumbs()
    let host = NSView() // holds the shown tab's view
    let minimap = Minimap() // inside the shown doc's scroll view (OverlayScrollView.side)
    var docs: [Doc] = []
    var gitState: (URL) -> GitState? = { _ in nil }
    var onSaved: () -> Void = {}
    /// Fired on selection change, doc switch, diagnostics change and LSP status change (t6b shows it in the status bar).
    var onStatus: ((StatusInfo) -> Void)?
    var onShowServers: () -> Void = {} // Settings, Language Servers page
    var current: Doc?
    var splitPane: SplitPane? // Split Editor: a second view on the right (EditorSplit.swift)
    let ui = EditorUIState() // find, hover and completion state (EditorUI.swift; used by EditorFind/EditorPopups)
    let watcher = DiskWatcher() // reloads files other programs change (Session.swift)
    var onTabs: () -> Void = {} // tabs opened, closed or switched: the session is saved
    var problems: [URL: [LSPDiagnostic]] = [:] // every file's latest diagnostics, for the problems list
    var findHeight: NSLayoutConstraint!
    var crumbsHeight: NSLayoutConstraint!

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
        LSPHub.shared.onTokens = { [weak self] d in self?.paint(d); self?.hintsSoon(d) }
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
            if let tv = d.textView as? EditorTextView, Prefs.inlayHints, d.lsp != nil, !d.viewportInside(tv.hintWindow) { // hints for the new window, once scrolling settles
                tv.hintWork?.cancel()
                let w = DispatchWorkItem { [weak self, weak d] in if let self, let d { self.hintsSoon(d) } }
                tv.hintWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
            }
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

    func textViewDidChangeSelection(_ n: Notification) {
        if let p = splitPane, p.textView === n.object as AnyObject { p.textView.updateBracketMatch(); return } // the caret features follow the left side
        guard let d = doc(n.object) else { return }
        d.gutter?.needsDisplay = true
        selectionChanged(d)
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
        if splitPane?.textView !== n.object as AnyObject { textChanged(d) } // completion and signature help follow the left side's caret
        else { splitPane?.gutter.needsDisplay = true; (d.textView as? EditorTextView)?.setSymbolMarks([]) }
        if length <= 100_000 { diffMarks(d) } // cheap: diff now (off main), no wait
        if d.lang?.pack.ts != nil { paint(d) } // tree-sitter already reparsed in didProcessEditing: recolor the changed lines now
        d.pending?.cancel()
        let work = DispatchWorkItem { [weak self, weak d] in
            guard let self, let d else { return }
            if d.lang?.pack.ts == nil || !d.syntax.repaint.isEmpty { self.paint(d) }
            d.lsp?.refreshTokens(d) // edits already went to the server one by one; this only asks for new colors
            self.hintsSoon(d)
            d.gutter?.updateThickness()
            if length > 100_000 && length <= 1_000_000 { self.diffMarks(d) }
        }
        d.pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { doc(view)?.undo }

    // Enter keeps the indent of the current line, one level more after a block opener (SmartIndent.swift). Tab / Shift-Tab shift a column selection or whole lines.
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
        let r = tv.selectedRange(), d = doc(tv)
        let unit = d.map { $0.usesTabs ? "\t" : String(repeating: " ", count: $0.indentStep) } ?? "\t"
        let (text, caret) = Indent.newline(s, r, unit: unit, lang: d?.lang, isCode: { d?.syntax.ts?.isCode($0) ?? true })
        tv.insertText(text, replacementRange: r)
        let tail = String(text.utf16.dropFirst(caret))! // what goes after the caret ({|} split); insertText may turn \n into \r\n
        if !tail.isEmpty { tv.setSelectedRange(NSRange(location: tv.selectedRange().location - (EditorTextView.lineEndings(tail, crlf: d?.crlf ?? false) as NSString).length, length: 0)) }
        return true
    }

    func doc(_ obj: Any?) -> Doc? {
        if let p = splitPane, p.textView === obj as AnyObject { return p.doc } // the split edits the same text: same doc, same undo
        return docs.first { $0.textView === obj as AnyObject }
    }

}
