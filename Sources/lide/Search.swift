import AppKit

/// One rg match, with the column and length already in UTF-16 (NSString) units.
struct Hit: Equatable {
    let path: String // relative to the root
    let line: Int // 1-based
    let col: Int
    let len: Int
    let text: String
}

/// For finding and running tools: keep absolute entries only, drop folders inside the project (a repo must not
/// plant its own "rg" or "gopls"), drop repeats. Whole path components are compared, after symlinks.
func sanitizePath(_ dirs: [String], root: URL?) -> [String] { sanitizePath(dirs, roots: root.map { [$0] } ?? []) }

/// Same, dropping folders inside any of the open folders.
func sanitizePath(_ dirs: [String], roots: [URL]) -> [String] {
    let rootPaths = roots.map { $0.resolvingSymlinksInPath().path }
    var seen = Set<String>()
    return dirs.compactMap { d in
        guard d.hasPrefix("/") else { return nil }
        let real = URL(fileURLWithPath: d).resolvingSymlinksInPath().path
        if rootPaths.contains(where: { pathInside(real, root: $0) }) { return nil }
        let clean = URL(fileURLWithPath: d).standardizedFileURL.path
        return seen.insert(clean).inserted ? clean : nil
    }
}

/// The open folders as search and go-to-file see them. One folder: paths relative to it (as before).
/// Several: each path starts with its folder's name, made unique ("app", "app (2)").
struct Folders: Equatable {
    let urls: [URL]
    let labels: [String]
    init(_ urls: [URL]) {
        self.urls = urls
        var used = Set<String>(), out: [String] = []
        for u in urls { // unique against every label so far, also a folder really named "app (2)"
            let n = u.lastPathComponent
            var l = n, k = 1
            while used.contains(l) { k += 1; l = "\(n) (\(k))" }
            used.insert(l)
            out.append(l)
        }
        labels = out
    }
    var key: String { urls.map(\.path).joined(separator: "\n") }
    // ponytail: a folder opened inside another open folder lists its files twice in search and go to file; dedupe if people nest folders
    var paths: [String] { urls.map(\.path) }

    /// The path shown for a file: relative to its folder (the deepest one), with that folder's name first when there are several.
    func rel(_ abs: String) -> String {
        let inside = urls.indices.filter { abs.hasPrefix(urls[$0].path + "/") }
        guard let i = inside.max(by: { urls[$0].path.count < urls[$1].path.count }) else { return abs }
        let r = String(abs.dropFirst(urls[i].path.count + 1))
        return urls.count == 1 ? r : labels[i] + "/" + r
    }

    /// Back from a shown path to the file.
    func url(_ rel: String) -> URL? {
        if rel.hasPrefix("/") { return URL(fileURLWithPath: rel) }
        guard let first = urls.first else { return nil }
        if urls.count == 1 { return first.appendingPathComponent(rel) }
        for (i, l) in labels.enumerated() where rel.hasPrefix(l + "/") { return urls[i].appendingPathComponent(String(rel.dropFirst(l.count + 1))) }
        return nil
    }
}

/// Search is ripgrep (rg on PATH): it is fast and already skips .gitignore'd files.
enum Ripgrep {
    static var dirs: [String] = sanitizePath((ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        + ["/opt/homebrew/bin", "/usr/local/bin"], root: nil)
    static var exe: String? { dirs.lazy.map { $0 + "/rg" }.first(where: FileManager.default.isExecutableFile) }

    /// The query is passed with -e so one starting with "-" is never read as a flag.
    static func textArgs(_ query: String, root: String) -> [String] { textArgs(query, roots: [root]) }
    static func textArgs(_ query: String, roots: [String]) -> [String] {
        ["--json", "--no-config", "--no-require-git", "--fixed-strings", "--smart-case", "--max-filesize", "4M", "-e", query, "--"] + roots
    }
    static func fileArgs(roots: [String]) -> [String] { ["--files", "--no-config", "--no-require-git", "--hidden", "-g", "!.git/", "--"] + roots }

    /// One line of "rg --json" output; nil for anything but a text match.
    static func parse(_ line: Data, root: String) -> Hit? {
        parse(line) { $0.hasPrefix(root + "/") ? String($0.dropFirst(root.count + 1)) : $0 }
    }
    static func parse(_ line: Data, rel: (String) -> String) -> Hit? {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], o["type"] as? String == "match",
              let d = o["data"] as? [String: Any],
              let path = (d["path"] as? [String: Any])?["text"] as? String, // binary names come as "bytes": skip
              let text = (d["lines"] as? [String: Any])?["text"] as? String,
              let n = d["line_number"] as? Int,
              let m = (d["submatches"] as? [[String: Any]])?.first,
              let start = m["start"] as? Int, let end = m["end"] as? Int
        else { return nil }
        let col = utf16(text, bytes: start)
        return Hit(path: rel(path), line: n, col: col, len: utf16(text, bytes: end) - col, text: text)
    }

    /// rg gives byte offsets; NSString wants UTF-16 offsets.
    static func utf16(_ s: String, bytes: Int) -> Int {
        String(decoding: s.utf8.prefix(bytes), as: UTF8.self).utf16.count
    }

    /// File name match: name contains query beats path contains query beats letters in order.
    static func rank(_ files: [String], _ query: String, limit: Int = 200) -> [String] {
        let q = query.lowercased()
        if q.isEmpty { return Array(files.prefix(limit)) }
        var scored: [(Int, String)] = []
        for f in files {
            let p = f.lowercased()
            let name = p.split(separator: "/").last.map(String.init) ?? p
            let s: Int
            if name.hasPrefix(q) { s = 0 } else if name.contains(q) { s = 1000 } else if p.contains(q) { s = 2000 }
            else if inOrder(q, p) { s = 3000 } else { continue }
            scored.append((s + p.count, f))
        }
        return scored.sorted { $0.0 < $1.0 }.prefix(limit).map(\.1)
    }

    private static func inOrder(_ q: String, _ p: String) -> Bool {
        var i = q.startIndex
        for c in p where i < q.endIndex && c == q[i] { i = q.index(after: i) }
        return i == q.endIndex
    }
}

/// Splits a byte stream into lines. A chunk may end mid-line or mid-UTF-8 character: 0x0A never occurs inside
/// a multi-byte character, so cutting on it is safe and the partial tail waits for the next chunk.
struct LineSplitter {
    private var buf = Data()
    mutating func feed(_ chunk: Data) -> [Data] {
        buf.append(chunk)
        guard let last = buf.lastIndex(of: 10) else { return [] }
        let lines = buf[..<last].split(separator: 10).map { Data($0) }
        buf = Data(buf[(last + 1)...])
        return lines
    }
    /// What is left at EOF (a last line without a newline).
    mutating func finish() -> [Data] { defer { buf = Data() }; return buf.isEmpty ? [] : [buf] }
}

/// Runs a process (rg) and streams its output lines: split and parsed on the reader thread, delivered to main in
/// batches at most every ~16 ms. cancel() kills it and drops everything still in flight.
final class RgRun {
    private var stop: (() -> Void)?

    private final class Session<T> {
        let lock = NSLock()
        var items: [T] = []
        var scheduled = false, dead = false
    }

    /// onBatch returns false when it has enough. exe is for tests; nil means rg.
    func start<T>(_ args: [String], exe: String? = nil, parse: @escaping (Data) -> T?, onBatch: @escaping ([T]) -> Bool, onEnd: @escaping (String?) -> Void) {
        cancel()
        guard let exe = exe ?? Ripgrep.exe else { onEnd("rg not found: brew install ripgrep"); return }
        let p = Process(), out = Pipe(), s = Session<T>()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice // else rg may read stdin
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Ripgrep.dirs.joined(separator: ":")
        p.environment = env
        var split = LineSplitter() // only touched by the reader callback, which is serial
        let flush: () -> Void = { [weak self] in // main
            s.lock.lock(); let items = s.items; s.items = []; s.scheduled = false; let dead = s.dead; s.lock.unlock()
            guard !dead, !items.isEmpty else { return }
            if !onBatch(items) { self?.cancel(); onEnd(nil) }
        }
        out.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            let isEOF = chunk.isEmpty
            if isEOF { h.readabilityHandler = nil }
            let parsed = (isEOF ? split.finish() : split.feed(chunk)).compactMap(parse)
            s.lock.lock()
            s.items += parsed
            let schedule = !isEOF && !parsed.isEmpty && !s.scheduled && !s.dead
            if schedule { s.scheduled = true }
            s.lock.unlock()
            if schedule { DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: flush) }
            if isEOF {
                DispatchQueue.main.async {
                    flush()
                    s.lock.lock(); let dead = s.dead; s.lock.unlock()
                    if !dead { onEnd(nil) }
                }
            }
        }
        stop = {
            s.lock.lock(); s.dead = true; s.items = []; s.lock.unlock()
            out.fileHandleForReading.readabilityHandler = nil
            if p.isRunning { p.terminate() }
        }
        do { try p.run() } catch { stop = nil; onEnd("can't run rg") }
    }

    func cancel() { stop?(); stop = nil }
}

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
