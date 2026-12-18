import AppKit

final class SearchWindow: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Cmd+Shift+O (files by name) and Cmd+Shift+F (text in all files), one panel for both.
final class SearchPanel: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate {
    enum Mode { case files, text }
    var folders = Folders([]) // the open folders; hits and file paths are shown relative to them
    var root: URL? { get { folders.urls.first } set { folders = Folders(newValue.map { [$0] } ?? []) } }
    private(set) var scope: URL? // Find in Folder: text search in this folder only (inside root)
    var onPick: (URL, Hit?) -> Void = { _, _ in }
    var onReplace: (_ query: String, _ files: [URL], _ truncated: Bool) -> Void = { _, _, _ in } // Opt-Enter in text mode
    private(set) var mode = Mode.files
    private(set) var files: [String] = []
    private(set) var shown: [String] = []
    private(set) var hits: [Hit] = []
    private var seenHits = Set<String>() // path:line:col so far in this run: a folder nested in another open folder lists its files twice
    enum Row: Equatable { case file(String, count: Int), hit(Int) }
    private(set) var rows: [Row] = [] // text mode: a header per file, then its matches
    let field = NSTextField()
    let status = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let rg = RgRun()
    private var filesRoot: Folders?
    private var lastText = ""
    private var pending: DispatchWorkItem?
    private static let maxHits = 2000
    private lazy var panel: SearchWindow = {
        let w = SearchWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 380), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.backgroundColor = Style.dyn { $0.panel }
        w.delegate = self
        let v = w.contentView!
        field.placeholderString = "Search"
        field.font = .systemFont(ofSize: 15)
        field.delegate = self
        field.focusRingType = .none
        field.drawsBackground = false
        field.isBordered = false
        field.textColor = Style.dyn { $0.text }
        status.textColor = Style.dyn { $0.muted }
        status.font = .systemFont(ofSize: 11)
        let col = NSTableColumn(identifier: .init("c"))
        table.addTableColumn(col)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 22
        table.style = .plain
        table.intercellSpacing = .zero
        table.target = self
        table.doubleAction = #selector(pickClicked)
        let sc = OverlayScrollView()
        sc.documentView = table
        sc.hasVerticalScroller = true
        sc.drawsBackground = false
        table.backgroundColor = .clear
        for x in [field, status, sc] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: v.topAnchor, constant: 30),
            field.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -12),
            status.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 4),
            status.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            sc.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 4),
            sc.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            sc.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            sc.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        return w
    }()

    func show(_ m: Mode, over parent: NSWindow, scope: URL? = nil) {
        guard !folders.urls.isEmpty else { return }
        mode = m
        self.scope = m == .text ? scope : nil
        let p = panel
        if p.parent == nil { parent.addChildWindow(p, ordered: .above) }
        let f = parent.frame
        p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.maxY - p.frame.height - 60))
        p.makeKeyAndOrderFront(nil)
        field.placeholderString = m == .files ? "Go to file by name" : scope.map { "Find in \($0.lastPathComponent)" } ?? "Find in all files"
        field.stringValue = m == .text ? lastText : ""
        field.selectText(nil)
        hits = []
        rows = []
        shown = []
        if m == .files { loadFiles(folders) } // cached list shows at once; a refresh runs off main
        queryChanged()
    }

    func close() {
        rg.cancel()
        guard let p = panel.parent else { panel.orderOut(nil); return }
        p.removeChildWindow(panel)
        panel.orderOut(nil)
        p.makeKey()
    }

    func windowDidResignKey(_ n: Notification) { close() }

    private func loadFiles(_ f: Folders) {
        files = FileIndex.shared.paths(f)
        filesRoot = f
        if files.isEmpty { status.stringValue = "listing files…" }
        FileIndex.shared.refresh(f) { [weak self] in
            guard let self, self.filesRoot == f else { return }
            self.files = FileIndex.shared.paths(f)
            if self.mode == .files { self.queryChanged() }
        }
    }

    func controlTextDidChange(_ n: Notification) { queryChanged() }

    func queryChanged() {
        let q = field.stringValue
        switch mode {
        case .files:
            guard !folders.urls.isEmpty else { return }
            FileIndex.shared.search(folders, q) { [weak self] top, total in // ranked off main, stale answers dropped
                guard let self, self.mode == .files else { return }
                self.shown = top
                if total > 0 || !self.files.isEmpty { self.status.stringValue = "\(top.count) of \(self.files.count) files" }
                self.reload()
            }
        case .text:
            lastText = q
            pending?.cancel()
            rg.cancel()
            guard q.count >= 2, !folders.urls.isEmpty else { hits = []; rows = []; status.stringValue = "type 2 or more characters"; reload(); return }
            let f = folders
            let w = DispatchWorkItem { [weak self] in self?.runText(q, f) }
            pending = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: w) // rg streams and the old run is cancelled, so a short debounce is enough
        }
    }

    private func runText(_ q: String, _ f: Folders) {
        hits = []
        seenHits = []
        rows = []
        status.stringValue = "searching…"
        reload()
        rg.start(Ripgrep.textArgs(q, roots: scope.map { [$0.path] } ?? f.paths), parse: { Ripgrep.parse($0, rel: f.rel) }, onBatch: { [weak self] batch in
            guard let self else { return false }
            for h in batch { self.add(h) }
            self.reload()
            return self.hits.count < SearchPanel.maxHits
        }, onEnd: { [weak self] err in
            guard let self else { return }
            let more = self.hits.count >= SearchPanel.maxHits ? "+" : ""
            let files = self.rows.filter { if case .file = $0 { true } else { false } }.count
            self.status.stringValue = err ?? "\(self.hits.count)\(more) matches in \(files) files" + (self.hits.isEmpty ? "" : "  ·  ⌥⏎ replace all")
            self.reload()
        })
    }

    /// rg prints each file's matches together, so a new path starts a new group.
    private func add(_ h: Hit) {
        guard seenHits.insert("\(h.path):\(h.line):\(h.col)").inserted else { return }
        if let i = rows.lastIndex(where: { if case .file = $0 { true } else { false } }),
           case let .file(p, n) = rows[i], p == h.path {
            rows[i] = .file(p, count: n + 1)
        } else {
            rows.append(.file(h.path, count: 1))
        }
        hits.append(h)
        rows.append(.hit(hits.count - 1))
    }

    private func reload() {
        table.reloadData()
        if table.numberOfRows > 0 && table.selectedRow < 0 {
            table.selectRowIndexes([mode == .text && table.numberOfRows > 1 ? 1 : 0], byExtendingSelection: false) // first match, not its header
        }
    }

    func numberOfRows(in t: NSTableView) -> Int { mode == .files ? shown.count : rows.count }

    func tableView(_ t: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { StyledRowView() }

    func tableView(_ t: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let cell = t.makeView(withIdentifier: .init("r"), owner: nil) as? NSTextField ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = .init("r")
            f.lineBreakMode = .byTruncatingTail
            return f
        }()
        let s = NSMutableAttributedString()
        let dim: [NSAttributedString.Key: Any] = [.foregroundColor: Style.dyn { $0.muted }, .font: NSFont.systemFont(ofSize: 12)]
        let main: [NSAttributedString.Key: Any] = [.foregroundColor: Style.dyn { $0.text }, .font: NSFont.systemFont(ofSize: 13)]
        if mode == .files {
            let p = shown[row] as NSString
            s.append(NSAttributedString(string: p.lastPathComponent + "  ", attributes: main))
            s.append(NSAttributedString(string: p.deletingLastPathComponent, attributes: dim))
        } else if case let .file(path, n) = rows[row] {
            let p = path as NSString
            s.append(NSAttributedString(string: p.lastPathComponent + "  ", attributes: [.foregroundColor: Style.dyn { $0.text }, .font: NSFont.boldSystemFont(ofSize: 13)]))
            s.append(NSAttributedString(string: p.deletingLastPathComponent + "  ", attributes: dim))
            s.append(NSAttributedString(string: "\(n)", attributes: dim))
        } else if case let .hit(i) = rows[row] {
            let h = hits[i]
            let ns = h.text as NSString
            let lead = ns.length - (h.text.drop { $0 == " " || $0 == "\t" } as Substring).utf16.count
            let code = ns.substring(from: lead).trimmingCharacters(in: .newlines)
            let shownCode = String(code.prefix(200))
            s.append(NSAttributedString(string: "      \(h.line)  ", attributes: dim))
            let start = s.length
            s.append(NSAttributedString(string: shownCode, attributes: [.foregroundColor: Style.dyn { $0.fg }, .font: Prefs.font]))
            let m = NSRange(location: start + h.col - lead, length: h.len)
            if m.location >= start && NSMaxRange(m) <= s.length {
                s.addAttributes([.backgroundColor: Style.dyn { $0.searchMatch }, .foregroundColor: Style.dyn { $0.text }], range: m) // the match
            }
        }
        cell.attributedStringValue = s
        return cell
    }

    // arrows move, Enter opens, Esc closes, while typing in the field
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let n = table.numberOfRows
        switch sel {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard n > 0 else { return true }
            let r = max(0, min(n - 1, table.selectedRow + (sel == #selector(NSResponder.moveDown(_:)) ? 1 : -1)))
            table.selectRowIndexes([r], byExtendingSelection: false)
            table.scrollRowToVisible(r)
        case #selector(NSResponder.insertNewline(_:)): pick(table.selectedRow)
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) where mode == .text: replaceAll() // Opt-Enter
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    @objc private func pickClicked() { pick(table.clickedRow) }

    /// The files with matches, for a replace across them.
    func replaceAll() {
        guard !hits.isEmpty else { NSSound.beep(); return }
        var seen = Set<String>(), files: [URL] = []
        for h in hits where seen.insert(h.path).inserted { if let u = folders.url(h.path) { files.append(u) } }
        let q = lastText, truncated = hits.count >= SearchPanel.maxHits
        close()
        onReplace(q, files, truncated)
    }

    func pick(_ row: Int) {
        guard row >= 0, row < table.numberOfRows else { return }
        var hit: Hit?
        if mode == .text {
            switch rows[row] {
            case let .hit(i): hit = hits[i]
            case let .file(p, _): hit = hits.first { $0.path == p } // header: its first match
            }
        }
        guard let url = folders.url(hit?.path ?? shown[row]) else { return }
        close()
        onPick(url, hit)
    }
}
