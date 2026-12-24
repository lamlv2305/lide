import AppKit

// Files changed by other programs, the tabs of each folder between launches, recent folders.

/// FSEvents on the folders of the open files. Recursive, so the callback filters by file name; the stat in checkDisk decides.
final class DiskWatcher {
    var onChange: ([String]) -> Void = { _ in }
    private var stream: FSEventStreamRef?
    private var dirs: [String] = []

    func watch(_ newDirs: [String]) {
        let sorted = Array(Set(newDirs)).sorted()
        guard sorted != dirs else { return }
        stop()
        dirs = sorted
        guard !sorted.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info, let list = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            Unmanaged<DiskWatcher>.fromOpaque(info).takeUnretainedValue().onChange(list)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, cb, &ctx, sorted as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1, flags) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    deinit { stop() } // the stream holds an unretained pointer to self

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s)
        stream = nil
        dirs = []
    }
}

extension EditorArea {
    /// Tests answer "reload and lose your changes?" here.
    static var askReloadHook: ((String) -> Bool)?

    func watchDisk() {
        watcher.onChange = { [weak self] paths in
            guard let self else { return }
            let names = Set(paths.map { ($0 as NSString).lastPathComponent })
            self.docs.filter { names.contains($0.url.lastPathComponent) }.forEach(self.checkDisk)
        }
        watcher.watch(docs.filter { !$0.untitled }.map { $0.url.resolvingSymlinksInPath().deletingLastPathComponent().path })
    }

    func checkAllDisk() { docs.forEach(checkDisk) }

    /// The file changed on disk: reload a clean tab in place (one undo step); ask before dropping unsaved changes, once per change.
    /// Large and read-only files are left alone; a deleted file keeps its text.
    func checkDisk(_ d: Doc) {
        guard d.loaded, !d.large, d.readOnlyReason == nil, let was = d.onDisk,
              let now = DiskWrite.stamp(d.url.resolvingSymlinksInPath().path), now.changed(from: was), now != d.diskAsked else { return }
        if d.dirty {
            guard NSApp?.isActive == true || EditorArea.askReloadHook != nil else { return } // asked when lide is in front again
            d.diskAsked = now
            let msg = "\(d.url.lastPathComponent) changed on disk. Reload it and lose your unsaved changes?"
            let reload: Bool
            if let h = EditorArea.askReloadHook { reload = h(msg) } else {
                let a = NSAlert()
                a.messageText = msg
                a.addButton(withTitle: "Keep My Changes")
                a.addButton(withTitle: "Reload")
                reload = a.runModal() == .alertSecondButtonReturn
            }
            guard reload else { return }
        }
        self.reload(d)
    }

    private func reload(_ d: Doc) {
        let target = d.url.resolvingSymlinksInPath()
        guard case .success(let (fh, stamp)) = DiskWrite.openRegular(target), stamp.size <= Doc.largeBytes,
              var data = try? fh.readToEnd() ?? Data() else { return }
        let bom = data.starts(with: [0xEF, 0xBB, 0xBF])
        if bom { data.removeFirst(3) }
        let (text, valid) = Doc.decode(data)
        guard valid else { return } // not UTF-8 any more: keep what we have
        let old = d.ns, n = old.length, m = text.length
        var pre = 0
        while pre < min(n, m) && old.character(at: pre) == text.character(at: pre) { pre += 1 }
        var suf = 0
        while suf < min(n, m) - pre && old.character(at: n - 1 - suf) == text.character(at: m - 1 - suf) { suf += 1 }
        let tv = d.textView, sel = tv.selectedRange(), clip = d.scroll.contentView.bounds.origin
        if pre < n || pre < m {
            let edit = [(NSRange(location: pre, length: n - pre - suf), text.substring(with: NSRange(location: pre, length: m - pre - suf)))]
            guard applyEdits(tv, edit) else { return }
            let a = mapOffset(sel.location, edit), b = mapOffset(NSMaxRange(sel), edit)
            tv.setSelectedRange(NSRange(location: a, length: max(0, b - a)))
            d.scroll.contentView.scroll(to: clip)
            d.scroll.reflectScrolledClipView(d.scroll.contentView)
        }
        d.hasBOM = bom
        let nl = text.range(of: "\n")
        if nl.location != NSNotFound { d.crlf = nl.location > 0 && text.character(at: nl.location - 1) == 13 }
        d.onDisk = stamp
        d.diskAsked = nil
        d.dirty = false
        updateTabs()
    }
}

// MARK: session and recent folders

func tildePath(_ p: String) -> String {
    let home = NSHomeDirectory()
    return p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
}

struct Session: Codable, Equatable {
    var files: [String]
    var active: Int
    var carets: [Int]
    var folders: [String]? = nil // folders added to this one's window (the workspace); nil in sessions saved before
}

extension AppDelegate {
    static let maxRecent = 10

    var recentRoots: [String] { sessionDefaults?.stringArray(forKey: "recentRoots") ?? [] }

    func noteRecent(_ url: URL) {
        guard let defaults = sessionDefaults else { return }
        let list = [url.path] + recentRoots.filter { $0 != url.path }
        defaults.set(Array(list.prefix(AppDelegate.maxRecent)), forKey: "recentRoots")
        let keep = Set(list.prefix(AppDelegate.maxRecent))
        var all = sessions
        for k in all.keys where !keep.contains(k) { all[k] = nil } // a session lives as long as its folder is recent
        sessions = all
        if !headless { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
    }

    /// The Dock menu of the app icon shows the system's recent list, also when lide is not running. Fill it once with the folders kept before.
    func seedDockRecents() {
        let dock = NSDocumentController.shared
        guard !headless, dock.recentDocumentURLs.count < 2 else { return } // 1: only the folder this launch opened
        for p in recentRoots.reversed() where FileManager.default.fileExists(atPath: p) { dock.noteNewRecentDocumentURL(URL(fileURLWithPath: p)) }
    }

    private var sessions: [String: Data] {
        get { sessionDefaults?.dictionary(forKey: "sessions") as? [String: Data] ?? [:] }
        set { sessionDefaults?.set(newValue, forKey: "sessions") }
    }

    func session(for root: URL) -> Session? { sessions[root.path].flatMap { try? JSONDecoder().decode(Session.self, from: $0) } }

    /// Open tabs, the active one and each caret, under the current folder.
    func saveSession() {
        guard sessionDefaults != nil, let root = search.root else { return }
        let docs = editor.docs.filter { !$0.untitled } // nothing on disk to reopen
        let s = Session(files: docs.map(\.url.path), active: docs.firstIndex { $0 === editor.current } ?? 0,
                        carets: docs.map { $0.textView.selectedRange().location },
                        folders: tree.roots.count > 1 ? tree.roots.dropFirst().map(\.url.path) : nil)
        var all = sessions
        all[root.path] = try? JSONEncoder().encode(s)
        sessions = all
    }

    /// Reopen the folder's last tabs: only the active one is shown (and laid out) now.
    func restoreSession(_ root: URL) {
        guard let s = session(for: root), !s.files.isEmpty else { return }
        var shown: Doc?
        for (i, path) in s.files.enumerated() where FileManager.default.fileExists(atPath: path) {
            guard let d = editor.open(URL(fileURLWithPath: path), show: false) else { continue }
            let caret = i < s.carets.count ? s.carets[i] : 0
            editor.whenLoaded(d) { [weak d] in
                guard let d else { return }
                let r = NSRange(location: min(caret, d.ns.length), length: 0)
                d.textView.setSelectedRange(r)
                if d.placed { d.textView.scrollRangeToVisible(r) }
            }
            if i == s.active || shown == nil { shown = d }
        }
        if let shown { editor.show(shown) }
    }

    @objc func openRecentPalette(_ sender: Any?) {
        let list = recentRoots
        let rows = list.map { ListRow(title: ($0 as NSString).lastPathComponent, hint: tildePath($0)) }
        palettes.show(in: rootView, placeholder: list.isEmpty ? "No recent folders" : "Open a recent folder…", items: rows) { [weak self] i in
            guard let self else { return }
            let hint = self.palettes.panel.shown[i].hint // shown is the filtered list
            if let p = list.first(where: { tildePath($0) == hint }) { self.openRecent(p) }
        }
    }

    @objc func openRecentItem(_ sender: NSMenuItem) { (sender.representedObject as? String).map(openRecent) }

    @objc func clearRecent(_ sender: Any?) {
        sessionDefaults?.removeObject(forKey: "recentRoots")
        sessionDefaults?.removeObject(forKey: "sessions")
        if !headless { NSDocumentController.shared.clearRecentDocuments(nil) }
        refreshHome()
    }

    func openRecent(_ path: String) {
        guard FileManager.default.fileExists(atPath: path) else {
            sessionDefaults?.set(recentRoots.filter { $0 != path }, forKey: "recentRoots")
            alert("\(path) is gone, so it was taken off the recent list.")
            return
        }
        open([URL(fileURLWithPath: path)])
    }

    /// File → Open Recent, filled when it opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu.title == "Open Recent" else { return }
        menu.removeAllItems()
        for p in recentRoots {
            let i = NSMenuItem(title: tildePath(p), action: #selector(openRecentItem(_:)), keyEquivalent: "")
            i.representedObject = p
            menu.addItem(i)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(NSMenuItem(title: "Clear Recent", action: #selector(clearRecent(_:)), keyEquivalent: ""))
    }
}

// MARK: self test

func sessionSelfTest() {
    let wasActive = Bench.active
    Bench.active = true
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lide-session-\(getpid())").standardizedFileURL
    let suite = "lide-selftest-\(getpid())"
    let defaults = UserDefaults(suiteName: suite)!
    defer {
        Bench.active = wasActive
        EditorArea.askReloadHook = nil
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: tmp)
    }
    func spin(_ secs: Double, until ok: () -> Bool = { false }) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    let proj = tmp.appendingPathComponent("proj"), other = tmp.appendingPathComponent("other")
    for d in [proj, other] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    func file(_ name: String, _ text: String) -> URL { let u = proj.appendingPathComponent(name); try? text.write(to: u, atomically: true, encoding: .utf8); return u }
    let a = file("a.go", "package a\n"), b = file("b.go", "package b\n\nfunc b() {}\n"), c = file("c.txt", "c\n")
    let lastRoot = UserDefaults.standard.string(forKey: "lastRoot") // openRoot saves it: keep the user's
    defer { if let lastRoot { UserDefaults.standard.set(lastRoot, forKey: "lastRoot") } else { UserDefaults.standard.removeObject(forKey: "lastRoot") } }
    func app() -> AppDelegate {
        let d = AppDelegate()
        d.headless = true
        d.sessionDefaults = defaults
        d.buildWindow()
        return d
    }
    func names(_ d: AppDelegate) -> [String] { d.editor.docs.map { $0.url.lastPathComponent } }

    // session: tabs, the active one and carets come back; only the active tab is laid out
    let one = app()
    one.open([proj])
    precondition(one.recentRoots == [proj.path], "opened folder is recent")
    [a, b, c].forEach { one.editor.open($0) }
    let bd = one.editor.docs[1]
    one.editor.show(bd)
    bd.textView.setSelectedRange(NSRange(location: 12, length: 0))
    one.saveSession()
    precondition(one.session(for: proj) == Session(files: [a.path, b.path, c.path], active: 1, carets: [0, 12, 0]), "session saved: \(String(describing: one.session(for: proj)))")
    let two = app()
    let t0 = Date()
    two.open([proj])
    let ms = Date().timeIntervalSince(t0) * 1000
    precondition(names(two) == ["a.go", "b.go", "c.txt"] && two.editor.current?.url.lastPathComponent == "b.go", "tabs restored in order, b active: \(names(two))")
    spin(2) { two.editor.current?.textView.selectedRange().location == 12 }
    precondition(two.editor.current?.textView.selectedRange().location == 12, "caret restored")
    precondition(!two.editor.docs[0].placed && !two.editor.docs[2].placed, "background tabs not laid out yet")
    precondition(ms < 500, "restoring 3 tabs took \(Int(ms)) ms")
    try? FileManager.default.removeItem(at: c)
    let three = app()
    three.open([proj])
    precondition(names(three) == ["a.go", "b.go"], "a deleted file is skipped")

    // workspace: an added folder comes back with the first one; taking out the first makes the next one first
    func paths(_ d: AppDelegate) -> [String] { d.workspace.map(\.standardizedFileURL.path) }
    let p0 = proj.standardizedFileURL.path, p1 = other.standardizedFileURL.path
    let w1 = app()
    w1.open([proj])
    w1.addFolder(other)
    w1.addFolder(other) // twice: once
    precondition(paths(w1) == [p0, p1] && LSPHub.shared.roots.map(\.standardizedFileURL.path) == [p0, p1], "two folders, servers know both: \(paths(w1))")
    precondition(w1.tree.outline.numberOfRows >= 2 && w1.tree.isRoot(w1.tree.outline.item(atRow: 0)), "each folder is a top row")
    precondition(w1.search.folders.urls.map(\.standardizedFileURL.path) == [p0, p1], "search and go to file see both folders")
    w1.saveSession()
    let w2 = app()
    w2.open([proj])
    precondition(paths(w2) == [p0, p1], "the added folder comes back with the first: \(paths(w2))")
    w2.removeFolder(proj)
    precondition(paths(w2) == [p1] && w2.search.root?.standardizedFileURL.path == p1, "first one out: the next is first")
    w2.removeFolder(other)
    precondition(paths(w2) == [p1], "the last folder stays")
    w2.open([proj])
    precondition(paths(w2) == [p0, p1], "proj's workspace was kept when it was left: \(paths(w2))")
    w2.removeFolder(other)
    precondition(paths(w2) == [p0], "a later folder out")
    w2.saveSession() // proj alone again, for the checks below

    // recent folders: newest first, no repeats, a gone folder is dropped with a message
    three.open([other])
    three.open([proj])
    precondition(three.recentRoots == [proj.path, other.path], "recent order: \(three.recentRoots)")
    try? FileManager.default.removeItem(at: other)
    var said: [String] = []
    alertSink = { said.append($0) }
    three.openRecent(other.path)
    alertSink = nil
    precondition(three.recentRoots == [proj.path] && said.count == 1, "gone folder dropped from recent")
    let menu = NSMenu(title: "Open Recent")
    three.menuNeedsUpdate(menu)
    precondition(menu.items.map(\.title) == [tildePath(proj.path), "", "Clear Recent"], "recent menu: \(menu.items.map(\.title))")

    // a file changed by another program: a clean tab reloads in place, one undo step; a dirty tab asks once
    let ed = three.editor
    let ad = ed.docs.first { $0.url.lastPathComponent == "a.go" }!
    ed.show(ad)
    ad.textView.setSelectedRange(NSRange(location: 7, length: 0))
    try? "package a\n\nvar x = 1\n".write(to: a, atomically: true, encoding: .utf8)
    spin(3) { ad.ns as String == "package a\n\nvar x = 1\n" }
    precondition(ad.ns as String == "package a\n\nvar x = 1\n" && !ad.dirty, "clean tab reloaded from disk (FSEvents): \(String(describing: ad.ns))")
    precondition(ad.textView.selectedRange().location == 7, "caret kept on reload")
    spin(0.05)
    ad.undo.undo()
    precondition(ad.ns as String == "package a\n" && ad.dirty, "reload is one undo step, and undoing it leaves the tab unsaved")
    ad.undo.redo()
    ad.dirty = true // an unsaved edit
    var asked = 0
    EditorArea.askReloadHook = { _ in asked += 1; return false }
    try? "package a\n\nvar x = 2\n".write(to: a, atomically: true, encoding: .utf8)
    spin(3) { asked > 0 }
    ed.checkDisk(ad)
    precondition(asked == 1 && ad.ns as String == "package a\n\nvar x = 1\n", "dirty tab: asked once, kept on No")
    EditorArea.askReloadHook = { _ in asked += 1; return true }
    try? "package a\n\nvar x = 3\n".write(to: a, atomically: true, encoding: .utf8)
    spin(3) { ad.ns as String == "package a\n\nvar x = 3\n" }
    precondition(asked == 2 && ad.ns as String == "package a\n\nvar x = 3\n" && !ad.dirty, "a newer change asks again; Yes reloads")
    ed.closeTabs(.all, of: ed.docs[0])
    precondition(three.session(for: proj)?.files == [], "closing every tab is saved too")
}
