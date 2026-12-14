import AppKit

signal(SIGPIPE, SIG_IGN) // a dead language server must not kill the editor

let args = CommandLine.arguments
let tracing = args.contains("--trace")
let traceStart = processStartTime()
/// lide --trace: print ms since process start for each step.
func trace(_ label: String, since: Date? = nil) {
    guard tracing else { return }
    let ms = since.map { Date().timeIntervalSince($0) * 1000 } ?? Date().timeIntervalSince(traceStart) * 1000
    FileHandle.standardError.write(String(format: "trace %8.1f ms  %@\n", ms, label).data(using: .utf8)!)
}

if args.contains("--selftest") { keepingSettings(selfTest); exit(0) }
if let i = args.firstIndex(of: "--lsp-check"), i + 1 < args.count { lspCheck(args[i + 1]) }
if let i = args.firstIndex(of: "--bench-open"), i + 1 < args.count {
    Bench.open(args[i + 1], png: args.firstIndex(of: "--png").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil })
}
if let i = args.firstIndex(of: "--bench-edit"), i + 1 < args.count { Bench.edit(args[i + 1]) }
if let i = args.firstIndex(of: "--ui-check"), i + 1 < args.count { exit(runUICheck(path: args[i + 1])) }
if args.contains("--render") { renderMain(args: args) }

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.regular)
app.run()

/// Tests flip settings and put them back, but a failed run stops before that: the next run puts back this snapshot first.
/// Only settings keys: recent folders and sessions belong to the user's own runs.
func keepingSettings(_ body: () -> Void) {
    let keys = ["autoClosePairs", "detectIndentation", "serverPaths", "fontName", "fontSize", "formatOnSave", "iconTheme", "indentGuides",
                "insertFinalNewline", "insertSpaces", "lineHeight", "tabSize", "themeDark", "themeLight", "trimTrailingWhitespace", "wordWrap", "lastRoot"]
    let d = UserDefaults.standard
    let snap = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-selftest-settings.plist")
    func restore(_ saved: [String: Any]) { for k in keys { if let v = saved[k] { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } } }
    if let saved = NSDictionary(contentsOf: snap) as? [String: Any] { restore(saved) } // the last run crashed
    else { NSDictionary(dictionary: Dictionary(uniqueKeysWithValues: keys.compactMap { k in d.object(forKey: k).map { (k, $0) } })).write(to: snap, atomically: true) }
    body()
    restore(NSDictionary(contentsOf: snap) as? [String: Any] ?? [:])
    try? FileManager.default.removeItem(at: snap)
}

func processStartTime() -> Date {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    sysctl(&mib, 4, &info, &size, nil, 0)
    let tv = info.kp_proc.p_un.__p_starttime
    return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
}

var alertSink: ((String) -> Void)? // tests collect messages here instead of showing a dialog
func alert(_ text: String) {
    if let alertSink { alertSink(text); return }
    let a = NSAlert()
    a.messageText = text
    a.runModal()
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    var window: NSWindow!
    let tree = FileTree()
    let editor = EditorArea()
    let git = GitWorkspace()
    private var gitChangeQueued = false // one repaint for N folders' git answers
    let search = SearchPanel()
    let settings = SettingsWindow()
    let rootView = RootView()
    let palettes = PaletteHost()
    var headless = false { didSet { if headless { sessionDefaults = nil } } } // --render: no frame autosave, no saved tabs or recent folders
    var sessionDefaults: UserDefaults? = .standard // tabs per folder and recent folders; nil: not kept
    private var appearanceObs: NSKeyValueObservation?
    private var themeFolder: ThemeFolder?

    /// The palette changed (a theme pick, or light/dark flipped): repaint everything that holds a fixed color.
    func themeChanged() {
        editor.themeChanged()
        tree.themeChanged()
        palettes.panel.restyle()
        restyleViews(in: [window] + [settings.window].compactMap { $0 })
    }

    /// A file in the themes folder was added, changed or removed.
    func reloadThemeFiles(_ dir: URL = Themes.fileDir) {
        let r = Themes.loadFiles(dir)
        Themes.setLoaded(r.themes, errors: r.errors)
        themeChanged()
        settings.refresh()
    }

    /// Window, panels and wiring. No ordering front, no activation: --render uses it too.
    func buildWindow() {
        UserServers.load()
        if !headless { // tests and --render never read the user's theme files
            let r = Themes.loadFiles(Themes.fileDir)
            Themes.setLoaded(r.themes, errors: r.errors)
            themeFolder = ThemeFolder(Themes.fileDir) { [weak self] in self?.reloadThemeFiles() }
        }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "lide"
        window.titlebarAppearsTransparent = true // traffic lights sit on our title bar
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar(identifier: "main") // empty: makes the title bar the compact toolbar height, so the window buttons sit centered in it
        window.toolbarStyle = .unifiedCompact
        window.delegate = self // appearance follows the system
        // syntax and LSP colors are written as plain temporary attributes: recolor when light/dark flips
        appearanceObs = window.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.themeChanged() }
        }
        if !headless { window.center(); window.setFrameAutosaveName("main") }
        rootView.split.addArrangedSubview(tree.view)
        rootView.split.addArrangedSubview(editor.view)
        window.contentView = rootView
        rootView.split.setPosition(260, ofDividerAt: 0)
        tree.onOpen = { [weak self] url in self?.editor.open(url) }
        rootView.titleBar.onSearch = { [weak self] in self?.showFilePalette() }
        rootView.activity.onClick = { [weak self] item, r in
            guard let self else { return }
            switch item {
            case .explorer: self.rootView.setPanel(!self.rootView.panelShown)
            case .search: self.findInFiles(nil)
            case .git: self.changedFilesMenu().popUp(positioning: nil, at: NSPoint(x: r.maxX, y: r.minY), in: self.rootView.activity)
            case .settings: self.settings.show()
            }
        }
        tree.menuItems = { [weak self] url, isDir in self?.treeMenuItems(url, isDir: isDir) ?? [] }
        editor.onTabs = { [weak self] in
            guard let self else { return }
            self.saveSession()
            self.rootView.titleBar.file = self.editor.current?.url.lastPathComponent ?? ""
            self.followActiveFolder()
            if self.editor.current != nil { self.hideHome() } // a document opened without a folder (servers.json)
        }
        tree.git = git
        settings.onChange = { [weak self] in self?.editor.applyFont(); self?.tree.refresh() }
        settings.onThemeChange = { [weak self] in self?.themeChanged() }
        settings.onOpenThemes = { [weak self] in
            try? FileManager.default.createDirectory(at: Themes.fileDir, withIntermediateDirectories: true)
            var isDir: ObjCBool = false // never open a file or app that sits at that path
            if FileManager.default.fileExists(atPath: Themes.fileDir.path, isDirectory: &isDir), isDir.boolValue {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: Themes.fileDir.path)
            }
            self?.themeFolder?.watch() // the folder may be new
        }
        settings.onFound = { [weak self] in // servers installed since launch
            self?.editor.docs.filter { $0.lsp == nil && !$0.large && $0.readOnlyReason == nil }.forEach { LSPHub.shared.attach($0) }
        }
        settings.onServerChange = { [weak self] cmd in self?.editor.restartServer(cmd) }
        search.onReplace = { [weak self] q, files, truncated in self?.askReplace(q, files, truncated: truncated) }
        search.onPick = { [weak self] url, hit in
            guard let self else { return }
            self.editor.open(url)
            if let hit { self.editor.select(line: hit.line, col: hit.col, len: hit.len) }
        }
        editor.gitState = { [weak self] url in self?.git.state(url, isDir: false) }
        editor.onSaved = { [weak self] in
            self?.git.refresh()
            if UserServers.load() { self?.editor.userServersChanged(); self?.settings.refresh() } // servers.json saved
        }
        editor.onStatus = { [weak self] in self?.rootView.status.info = $0 }
        rootView.status.onTrust = { [weak self] in self?.trustWorkspace() }
        rootView.onDropFiles = { [weak self] urls in DispatchQueue.main.async { self?.open(urls) } } // after the drop returns, so Finder is not held
        rootView.status.onClick = { [weak self] c in
            guard let self else { return nil }
            switch c {
            case .position: self.goToLine(nil); return nil
            case .indent: return self.editor.indentMenu()
            case .eol: return self.editor.eolMenu()
            case .lsp: return self.editor.lspMenu()
            }
        }
        editor.onShowServers = { [weak self] in self?.settings.show(.servers) }
        settings.onEditServers = { [weak self] in
            let u = UserServers.url
            if !FileManager.default.fileExists(atPath: u.path) {
                try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? UserServers.example.write(to: u, atomically: true, encoding: .utf8)
            }
            self?.editor.open(u)
            self?.window.makeKeyAndOrderFront(nil)
        }
        NotificationCenter.default.addObserver(forName: LSPHub.trustDidChange, object: nil, queue: .main) { [weak self] _ in self?.editor.emitStatus(); self?.git.refresh() } // git may now be allowed to run
        setupEditorCommands()
        git.onChange = { [weak self] in
            guard let self, !self.gitChangeQueued else { return }
            self.gitChangeQueued = true
            DispatchQueue.main.async { [weak self] in // each folder answers on its own: coalesce
                guard let self else { return }
                self.gitChangeQueued = false
                self.tree.refresh(); self.editor.updateTabs(); self.editor.reloadBases()
                self.rootView.status.branch = self.git.branch(for: self.editor.current?.url)
                self.rootView.activity.gitCount = self.git.changed.count
            }
        }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        trace("didFinishLaunching")
        NSApp.mainMenu = buildMenu()
        trace("menu built")
        buildWindow()
        trace("window built")
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        trace("window ordered front")

        DispatchQueue.main.async {
            let ms = Int(Date().timeIntervalSince(processStartTime()) * 1000)
            FileHandle.standardError.write("lide: first window after \(ms) ms\n".data(using: .utf8)!)
        }
        // lide [folder | file …], or Finder/Dock opens; none: reopen last folder, else the home screen
        let argURLs = args.dropFirst().filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        applyLaunch(launchURLs + argURLs)
        trace("file visible")
        DispatchQueue.main.async { LSPHub.shared.resolvePath(); self.git.refresh() } // after the window and file are up
        if args.contains("--snap") { // tests: write the window number for a screenshot, then quit
            Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { _ in
                if args.contains("--settings") { self.settings.show() }
                let n = args.contains("--settings") ? self.settings.windowNumber : self.window.windowNumber
                try? "\(n)".write(toFile: (NSTemporaryDirectory() as NSString).appendingPathComponent("lide-snap"), atomically: true, encoding: .utf8)
            }
            Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { _ in exit(0) }
        }
        if args.contains("--search-check") { Timer.scheduledTimer(withTimeInterval: 0, repeats: false) { _ in self.searchCheck() } }
        if args.contains("--edit-check") { Timer.scheduledTimer(withTimeInterval: 0, repeats: false) { _ in self.editCheck() } } // a timer, so spins can still drain the main queue
    }

    /// lide <repo>/main.go --search-check: both search panels through the real app. Writes window ids to NSTemporaryDirectory()/lide-search-check for screenshots.
    func searchCheck() {
        func spin(_ s: Double) { RunLoop.main.run(until: Date() + s) }
        func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); exit(1) } }
        func selected() -> String { editor.current.map { ($0.textView.string as NSString).substring(with: $0.textView.selectedRange()) } ?? "" }
        search.show(.files, over: window)
        search.field.stringValue = "notes"
        search.queryChanged()
        for _ in 0..<50 where search.shown.first != "docs/notes.md" { spin(0.1) }
        check(search.shown.first == "docs/notes.md", "file search ranks docs/notes.md first, got \(search.shown.prefix(3))")
        check(!search.files.contains { $0.hasPrefix("build/") }, "ignored files not listed")
        search.pick(0)
        check(editor.current?.url.lastPathComponent == "notes.md", "picked file opens")
        for (q, file) in [("--verbose", "notes.md"), ("target", "notes.md")] {
            search.show(.text, over: window)
            search.field.stringValue = q
            search.queryChanged()
            for _ in 0..<50 where search.hits.isEmpty { spin(0.1) }
            check(!search.hits.isEmpty, "text search finds \(q)")
            check(search.rows.first == .file("docs/notes.md", count: 1) && search.rows.count == 2, "grouped by file: \(search.rows)")
            search.pick(0) // the header opens its first match
            check(editor.current?.url.lastPathComponent == file && selected() == q, "jump selects \(q), got '\(selected())'")
        }
        search.show(.text, over: window)
        search.field.stringValue = "SECRET_IN_IGNORED"
        search.queryChanged()
        spin(1)
        check(search.hits.isEmpty, "ignored files not searched")
        search.field.stringValue = "func"
        search.queryChanged()
        spin(1)
        try? "\(window.windowNumber) \(window.childWindows?.first?.windowNumber ?? 0)".write(toFile: (NSTemporaryDirectory() as NSString).appendingPathComponent("lide-search-check"), atomically: true, encoding: .utf8)
        spin(2.5)
        // tab right-click actions (main.go, notes.md open; both clean)
        check(editor.docs.count == 2, "two tabs open")
        editor.closeTabs(.right, of: editor.docs[0])
        check(editor.docs.map { $0.url.lastPathComponent } == ["main.go"], "close to the right")
        editor.open(URL(fileURLWithPath: (editor.docs[0].url.deletingLastPathComponent().path as NSString).appendingPathComponent("docs/notes.md")))
        editor.closeTabs(.others, of: editor.docs[1])
        check(editor.docs.map { $0.url.lastPathComponent } == ["notes.md"], "close others")
        editor.open(editor.docs[0].url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("main.go"))
        editor.closeTabs(.all, of: editor.docs[0])
        check(editor.docs.isEmpty && editor.current == nil, "close all")
        print("search-check ok")
        exit(0)
    }

    /// lide --edit-check <file>: type, undo, save through the real app, then exit. Use a scratch copy.
    func editCheck() {
        func spin(_ s: Double) { RunLoop.main.run(until: Date() + s) }
        func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); exit(1) } }
        if let root = search.root { LSPHub.trustForThisRun(root) } // a flag the user typed: servers may run, not saved
        guard let d = editor.current else { check(false, "no open doc"); return }
        let clip = d.scroll.contentView
        check(d.scroll.scrollerStyle == .overlay && d.scroll.horizontalScroller?.scrollerStyle == .overlay, "overlay scrollbars")
        check(clip.bounds.origin.x == -clip.contentInsets.left, "text not hidden under the gutter (clip x \(clip.bounds.origin.x), inset \(clip.contentInsets.left))")
        for _ in 0..<100 where d.tokens.isEmpty { spin(0.1) } // let gopls answer
        check(!d.tokens.isEmpty, "LSP tokens after open")
        func checkEdge(_ when: String) {
            // column 0 visible right of the gutter (AppKit's scroll-to-caret may hide the left padding, not text)
            let col0 = d.textView.textContainerOrigin.x + (d.textView.textContainer?.lineFragmentPadding ?? 0)
            check(clip.bounds.origin.x + clip.contentInsets.left <= col0, "text not under gutter \(when) (clip x \(clip.bounds.origin.x), inset \(clip.contentInsets.left))")
        }
        for _ in 0..<20 where d.base == nil { spin(0.1) } // git copy, if the file is in a repo
        let inGit = d.base != nil
        let marksAtOpen = d.marks
        let original = d.textView.string
        d.textView.insertText("// hi\n", replacementRange: NSRange(location: 0, length: 0))
        for _ in 0..<100 where d.tokensVersion != d.version { spin(0.1) }
        let len = (d.textView.string as NSString).length
        check(d.dirty, "dirty after typing")
        check(d.tokensVersion == d.version && !d.tokens.isEmpty, "fresh LSP tokens after edit")
        check(d.tokens.allSatisfy { NSMaxRange($0.0) <= len }, "tokens in range")
        if inGit {
            for _ in 0..<20 where !d.marks.added.contains(0) { spin(0.1) }
            check(d.marks.added.contains(0), "green bar on typed line, got \(d.marks)")
        }
        // to the window, where the menu's undo: lands; a test-launched app has no key window for a nil target
        let sent = NSApp.sendAction(Selector(("undo:")), to: d.textView.window, from: nil)
        check(sent, "undo: handled")
        check(d.textView.string == original, "undo")
        if inGit { // typing Enter like a person: bars should follow within a frame or two
            var ms: [Int] = []
            for _ in 0..<20 {
                d.barsLatency = -1
                d.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                for _ in 0..<500 where d.barsLatency < 0 { spin(0.001) }
                ms.append(Int(d.barsLatency * 1000))
                spin(0.08)
            }
            print("enter -> bars ms:", ms.sorted(), "max", ms.max()!)
            check(ms.max()! < 50, "bars follow typing within 50 ms")
            for _ in 0..<20 { NSApp.sendAction(Selector(("undo:")), to: d.textView.window, from: nil) }
            spin(0.3)
            check(d.textView.string == original, "undo enters")
        }
        if inGit {
            for _ in 0..<20 where d.marks != marksAtOpen { spin(0.1) }
            check(d.marks == marksAtOpen, "bars back after undo")
        }
        d.textView.insertText("// saved\n", replacementRange: NSRange(location: 0, length: 0))
        chmod(d.url.path, 0o755) // after open, like `chmod +x` from a terminal: save must keep the mode the file has NOW (a scratch copy is usually 644)
        NSApp.sendAction(#selector(save(_:)), to: nil, from: nil)
        check((try? String(contentsOf: d.url, encoding: .utf8)) == d.textView.string, "saved bytes match")
        check(!d.dirty, "clean after save")
        let mode = (try? FileManager.default.attributesOfItem(atPath: d.url.path))?[.posixPermissions] as? Int
        check(mode == 0o755, "file mode kept, got \(String(mode ?? -1, radix: 8))")
        let fontAt0 = { (d.textView.textStorage!.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize }
        NSApp.sendAction(#selector(biggerFont(_:)), to: nil, from: nil)
        check(Prefs.font.pointSize == Prefs.defaultFont.pointSize + 1 && fontAt0() == Prefs.font.pointSize, "bigger font applied")
        checkEdge("after bigger font")
        NSApp.sendAction(#selector(resetFont(_:)), to: nil, from: nil)
        check(Prefs.font == Prefs.defaultFont && fontAt0() == Prefs.defaultFont.pointSize, "reset font")
        check(UserDefaults.standard.string(forKey: "fontName") == Prefs.defaultFont.fontName, "font saved")
        checkEdge("after font reset")
        // more digits in the line count -> wider gutter
        let digitsBefore = d.gutter?.ruleThickness ?? 0
        let lines = d.starts.count, digits = max(3, String(lines).count)
        let toNextDigit = Int(pow(10, Double(digits))) - lines + 1
        d.textView.insertText(String(repeating: "\n", count: toNextDigit), replacementRange: NSRange(location: 0, length: 0))
        spin(0.4)
        check((d.gutter?.ruleThickness ?? 0) > digitsBefore, "gutter grows with line count")
        checkEdge("after gutter grew")
        NSApp.sendAction(Selector(("undo:")), to: d.textView.window, from: nil)
        spin(0.4)
        checkEdge("after gutter shrank")
        let lm = d.textView.layoutManager!
        let lineRect = lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        check(lineRect.height == (Prefs.font.pointSize * 1.5).rounded(), "line height 1.5x, got \(lineRect.height)")
        // scroll to the end: regex colors and LSP tokens must follow the viewport
        let ns = { d.textView.string as NSString }
        d.textView.scrollRangeToVisible(NSRange(location: ns().length, length: 0))
        for _ in 0..<100 where d.lsp != nil && !d.tokenRange.contains(ns().length - 2) { spin(0.1) }
        spin(0.3)
        let lastFunc = ns().range(of: "func", options: .backwards)
        if lastFunc.location != NSNotFound {
            let c = d.textView.layoutManager!.temporaryAttribute(.foregroundColor, atCharacterIndex: lastFunc.location, effectiveRange: nil) as? NSColor
            // tree-sitter paints Style palette colors (not Theme's dynamic ones), so compare with the palette for this appearance
            check(c == Style.pal(d.textView.effectiveAppearance).color(for: "keyword"), "keyword colored after scrolling to the end")
        }
        if d.lsp != nil { check(d.tokenRange.contains(ns().length - 2), "LSP tokens cover the end after scrolling") }
        // no wrap: the first line (long, with tabs, in the wide test file) is one visual line
        let firstLine = (d.textView.string as NSString).lineRange(for: NSRange(location: 0, length: 0))
        let glyphs = lm.glyphRange(forCharacterRange: firstLine, actualCharacterRange: nil)
        var fragments = 0
        lm.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, _ in fragments += 1 }
        check(fragments == 1, "first line not wrapped, got \(fragments) line fragments")
        check(d.textView.textLayoutManager == nil && lm.allowsNonContiguousLayout, "TextKit 1, non-contiguous")
        // tab size 8: lines stay one row (width is re-measured) and text stays clear of the gutter
        Prefs.tabSize = 8
        editor.applyFont()
        var frags8 = 0
        lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(forCharacterRange: (d.textView.string as NSString).lineRange(for: NSRange(location: 0, length: 0)), actualCharacterRange: nil)) { _, _, _, _, _ in frags8 += 1 }
        check(frags8 == 1, "first line one row at tab size 8, got \(frags8)")
        checkEdge("at tab size 8")
        UserDefaults.standard.removeObject(forKey: "tabSize")
        editor.applyFont()
        print("edit-check ok")
        exit(0)
    }

    private var launchURLs: [URL] = [] // Finder/Dock opens can arrive before didFinishLaunching

    func application(_ s: NSApplication, open urls: [URL]) {
        if window == nil { launchURLs += urls } else { open(urls) }
    }

    /// Finder, Dock, window drops and the lide command: a folder becomes the project, files open as tabs.
    func open(_ urls: [URL]) {
        func isDir(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        let urls = urls.map { $0.standardizedFileURL }
        if let dir = urls.last(where: isDir), dir.path != search.root?.path { openRoot(dir) }
        let files = urls.filter { !isDir($0) }
        if search.root == nil, let f = files.first { openRoot(f.deletingLastPathComponent()) }
        files.forEach { editor.open($0) }
        if NSApp.isRunning { window.makeKeyAndOrderFront(nil) }
    }

    /// Open a folder as the first one. folders: the others; nil takes the ones saved with this folder's session.
    func openRoot(_ url: URL, folders: [URL]? = nil) {
        if search.root?.path != url.path { saveSession() } // the folder being left, with its workspace, before the tree changes
        var all = [url]
        for f in folders ?? (session(for: url)?.folders ?? []).filter { FileManager.default.fileExists(atPath: $0) }.map({ URL(fileURLWithPath: $0) })
            where !all.contains(where: { $0.standardizedFileURL.path == f.standardizedFileURL.path }) { all.append(f) }
        hideHome()
        tree.setRoots(all)
        window.title = url.lastPathComponent
        rootView.titleBar.project = tildePath(url.path)
        editor.crumbs.root = url
        if !headless { UserDefaults.standard.set(url.path, forKey: "lastRoot") } // --render and tests keep the user's
        noteRecent(url)
        git.roots = all
        search.folders = Folders(all)
        if NSApp.isRunning { git.refresh() } // at launch this waits until the window is up
        LSPHub.shared.reset(roots: all) // once, for every folder
        reattachAll()
        if editor.docs.isEmpty { restoreSession(url) } // its tabs attach as they load
        followActiveFolder()
    }

    /// The open folders, the first one first (search, git and the session belong to it for now).
    var workspace: [URL] { tree.roots.map(\.url) }

    /// Add a folder to this window. It gets its own trust; every server restarts (none may keep a PATH that holds it).
    func addFolder(_ url: URL) { addFolders([url]) }

    /// Several at once: one server restart for all of them.
    func addFolders(_ urls: [URL]) {
        var added = false
        for url in urls {
            let u = url.standardizedFileURL
            guard !workspace.contains(where: { $0.standardizedFileURL.path == u.path }) else { continue }
            if workspace.isEmpty { openRoot(u, folders: []); continue }
            tree.addRoot(u)
            added = true
        }
        if added { foldersChanged() }
    }

    /// Take a folder out of this window (its files stay open). The first one out: the next becomes first. The last one stays.
    func removeFolder(_ url: URL) {
        let p = url.standardizedFileURL.path
        let rest = workspace.filter { $0.standardizedFileURL.path != p }
        guard !rest.isEmpty, rest.count < workspace.count else { return }
        if workspace.first?.standardizedFileURL.path == p {
            openRoot(rest[0], folders: Array(rest.dropFirst())) // these folders, not the ones saved with rest[0]
        } else {
            tree.removeRoot(url)
            foldersChanged()
        }
    }

    /// Breadcrumbs, the title box and the branch follow the folder of the active file.
    func followActiveFolder() {
        let url = editor.current?.url
        let folder = url.flatMap { LSPHub.shared.folder(for: $0) } ?? search.root
        editor.crumbs.root = folder
        if let folder { rootView.titleBar.project = tildePath(folder.path) }
        rootView.status.branch = git.branch(for: url)
    }

    private func foldersChanged() {
        search.folders = Folders(workspace)
        git.roots = workspace
        git.refresh()
        LSPHub.shared.reset(roots: workspace)
        reattachAll()
        saveSession()
        followActiveFolder()
        editor.emitStatus()
    }

    /// After the servers were reset: every open, loaded, editable tab goes to its folder's server (others attach when they load).
    private func reattachAll() {
        for d in editor.docs {
            d.lsp = nil
            if d.loaded && !d.large && d.readOnlyReason == nil && !Bench.active { LSPHub.shared.attach(d) }
        }
    }

    @objc func addFolderToWorkspace(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.beginSheetModal(for: window) { r in
            if r == .OK { self.addFolders(panel.urls) }
        }
    }

    /// The activity bar's Git icon: changed files; a click opens one.
    func changedFilesMenu() -> NSMenu {
        let m = NSMenu()
        let files = git.changed
        for (rel, url) in files.prefix(50) { // ponytail: first 50; a source-control view would list them all
            let it = ActionItem(rel) { [weak self] in self?.editor.open(url) }
            it.image = Icons.icon(for: url, isDir: false, expanded: false)
            m.addItem(it)
        }
        if files.count > 50 { let e = NSMenuItem(title: "and \(files.count - 50) more", action: nil, keyEquivalent: ""); e.isEnabled = false; m.addItem(e) }
        if files.isEmpty { let e = NSMenuItem(title: git.branch.isEmpty ? "Not a git repository" : "No changes", action: nil, keyEquivalent: ""); e.isEnabled = false; m.addItem(e) }
        return m
    }

    @objc func openFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.beginSheetModal(for: window) { r in
            if r == .OK, let url = panel.url { self.openRoot(url) }
        }
    }

    @objc func openFile(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { r in
            guard r == .OK else { return }
            if self.tree.root == nil, let first = panel.urls.first { self.openRoot(first.deletingLastPathComponent()) }
            panel.urls.forEach { self.editor.open($0) }
        }
    }

    @objc func goToFile(_ sender: Any?) { showFilePalette() }

    /// Ctrl-G or a click on Ln/Col: "42" or "42:7" (column counts a tab as its width, as the status bar does).
    @objc func goToLine(_ sender: Any?) {
        guard let d = editor.current else { return }
        let total = d.starts.count
        palettes.show(in: rootView, placeholder: "Go to line 1–\(total), or line:column", items: [], filter: { q, _ in
            guard let (l, c) = parseLineCol(q) else { return [ListRow(title: "Type a line number between 1 and \(total)")] }
            return [ListRow(title: c > 1 ? "Go to line \(min(l, total)), column \(c)" : "Go to line \(min(l, total))")]
        }) { [weak self] _ in
            guard let self, let (l, c) = parseLineCol(self.palettes.panel.query) else { return }
            self.editor.goTo(line: l, column: c)
        }
    }
    @objc func commandPalette(_ sender: Any?) { showCommandPalette() }

    /// Cmd-P: files of the open folder, ranked off main by FileIndex as you type.
    func showFilePalette(query: String = "") {
        let f = search.folders
        guard !f.urls.isEmpty else { return }
        var paths: [String] = []
        func apply(_ q: String) {
            FileIndex.shared.search(f, q) { [weak self] top, _ in
                guard let self, self.palettes.isOpen else { return }
                paths = top
                self.palettes.panel.items = FileIndex.rows(top, query: q)
            }
        }
        palettes.show(in: rootView, placeholder: "Go to file…", items: [], filter: { _, items in items }, onQuery: apply) { [weak self] i in
            guard let self, i < paths.count else { return }
            if let u = f.url(paths[i]) { self.editor.open(u) }
        }
        if !query.isEmpty { palettes.panel.reset(query: query) }
        apply(query)
        FileIndex.shared.refresh(f) { [weak self] in if self?.palettes.isOpen == true { apply(self?.palettes.panel.query ?? "") } }
    }

    /// Status bar click and "Workspace: Trust Folder". Asks first: language servers run project code.
    /// ponytail: switch to editor.trustWorkspace() when it lands (same alert + LSPHub.trust).
    func trustWorkspace(_ folder: URL? = nil) {
        guard let root = folder ?? editor.current.flatMap({ LSPHub.shared.folder(for: $0.url) }) ?? search.root else { return } // the active file's folder: each is trusted on its own
        let a = NSAlert()
        a.messageText = "Trust the authors of \"\(root.lastPathComponent)\"?"
        a.informativeText = "Language servers (gopls, rust-analyzer, typescript-language-server) run code from this folder: build scripts, plugins and node_modules. Trust it only if you trust where it came from. Highlighting works without trust."
        a.addButton(withTitle: "Trust Folder")
        a.addButton(withTitle: "Stay in Restricted Mode")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        if !LSPHub.trust(root) { alert("Can't trust this folder. lide refuses \"/\", your home folder and its parents, top-level folders like /Volumes, /tmp and /opt, a whole disk (/Volumes/<disk>), and ~/Downloads, ~/Desktop and ~/Documents themselves. Open a project folder inside them instead.") }
    }

    /// "Theme…": all themes, the highlighted one is shown live, Esc puts the saved one back, Enter saves it in its own (dark or light) slot.
    func showThemePicker() {
        let cur = Style.pal(window.effectiveAppearance), all = Themes.all // the rows index this list, even if theme files reload while it is open
        let theme = { [weak self] (i: Int) -> Pal? in self.flatMap { s in s.palettes.panel.shown.indices.contains(i) ? all[s.palettes.panel.shown[i].tag] : nil } }
        palettes.show(in: rootView, placeholder: "Color theme…", items: Themes.rows,
                      onSelect: { [weak self] i in if let p = theme(i) { Themes.preview(p, current: cur); self?.themeChanged() } },
                      onClose: { [weak self] picked in if !picked { Themes.cancelPreview(); self?.themeChanged() } },
                      preselect: all.firstIndex { $0.name == cur.name }) { [weak self] i in
            guard let self, let p = theme(i) else { return }
            Themes.pick(p)
            self.themeChanged()
            self.settings.refresh()
            if p.dark != cur.dark { self.rootView.status.flash("Saved as \(p.dark ? "dark" : "light") theme") }
        }
    }

    /// Editor section of the command palette. Hints match the key handling in EditorUI.
    func setupEditorCommands() {
        let e = editor
        extraCommands = [
            ("Workspace: Trust Folder", "", { [weak self] in self?.trustWorkspace() }),
            ("Theme…", "", { [weak self] in self?.showThemePicker() }),
            ("Editor: Find", "⌘F", { e.showFind() }),
            ("Editor: Find Next", "⌘G", { e.findNext() }),
            ("Editor: Find Previous", "⇧⌘G", { e.findPrevious() }),
            ("Editor: Go to Definition", "F12", { e.goToDefinition() }),
            ("Editor: Show Hover", "", { e.showHover() }),
            ("Editor: Trigger Completion", "⌃Space", { e.triggerCompletion() }),
            ("Editor: Close Tab", "⌘W", { e.closeTab() }),
            ("Editor: Next Tab", "⌘}", { e.nextTab() }),
            ("Editor: Previous Tab", "⌘{", { e.prevTab() }),
        ]
    }

    /// Shift-Cmd-P: every menu action, then the Editor section (extraCommands).
    var extraCommands: [(title: String, hint: String, run: () -> Void)] = []
    func showCommandPalette() {
        let cmds = (NSApp.mainMenu?.commands() ?? []).filter { c in
            ![#selector(commandPalette(_:)), #selector(NSResponder.performTextFinderAction(_:)), #selector(closeTab(_:)), #selector(nextTab(_:)), #selector(prevTab(_:))].contains(c.item.action!) // Editor section has these
                && NSApp.target(forAction: c.item.action!, to: c.item.target, from: c.item) != nil
        }
        let rows = cmds.map { ListRow(title: $0.title, hint: $0.hint) } + extraCommands.map { ListRow(title: $0.title, hint: $0.hint) }
        palettes.show(in: rootView, placeholder: "Run a command…", items: rows) { [weak self] i in
            guard let self else { return }
            let t = self.palettes.panel.shown[i].title // shown is the filtered list, the closure gets its index
            if let c = cmds.first(where: { $0.title == t }) { NSApp.sendAction(c.item.action!, to: c.item.target, from: c.item) }
            else { self.extraCommands.first { $0.title == t }?.run() }
        }
    }
    @objc func findInFiles(_ sender: Any?) { search.show(.text, over: window) }
    @objc func replaceInFiles(_ sender: Any?) {
        search.show(.text, over: window)
        search.status.stringValue = "type the text to replace, then ⌥⏎"
    }

    /// After Opt-Enter in Find in Files: ask for the new text, then change every match in those files (left unsaved).
    func askReplace(_ query: String, _ files: [URL], truncated: Bool) {
        guard !truncated else { alert("More than 2000 matches: the list was cut short, so not every match would be replaced. Narrow the search first."); return }
        let a = NSAlert()
        a.messageText = "Replace “\(query)” in \(files.count) file\(files.count == 1 ? "" : "s")"
        a.informativeText = query.contains(where: \.isUppercase) ? "Matches the case you typed." : "Ignores case, like the search (type a capital letter to match case)."
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        f.placeholderString = "Replace with"
        a.accessoryView = f
        a.addButton(withTitle: "Replace All")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return }
        editor.replaceInFiles(query, with: f.stringValue, in: files) { n, skipped in
            if !skipped.isEmpty { alert("Replaced \(n). Skipped (read-only or too large): \(skipped.joined(separator: ", "))") }
        }
    }

    @objc func setIconTheme(_ sender: NSMenuItem) {
        guard let t = (sender.representedObject as? String).flatMap(IconTheme.init) else { return }
        Icons.theme = t
        tree.refresh()
        settings.reload()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(setIconTheme(_:)) {
            item.state = (item.representedObject as? String) == Icons.theme.rawValue ? .on : .off
        }
        return true
    }

    func applicationDidBecomeActive(_ n: Notification) { git.refresh(); editor.checkAllDisk() }

    @objc func save(_ sender: Any?) { editor.saveCurrent() }
    @objc func revertChange(_ sender: Any?) { editor.revertAtCaret() }
    @objc func closeTab(_ sender: Any?) { editor.closeCurrent() }
    @objc func nextTab(_ sender: Any?) { editor.cycle(1) }

    // MARK: font

    @objc func showFonts(_ sender: Any?) {
        let fm = NSFontManager.shared
        fm.target = self
        fm.setSelectedFont(Prefs.font, isMultiple: false)
        fm.orderFrontFontPanel(sender)
    }

    @objc func changeFont(_ sender: NSFontManager?) {
        guard let sender else { return }
        setFont(sender.convert(Prefs.font))
    }

    @objc func biggerFont(_ sender: Any?) { setFont(NSFontManager.shared.convert(Prefs.font, toSize: min(Prefs.font.pointSize + 1, 40))) }
    @objc func smallerFont(_ sender: Any?) { setFont(NSFontManager.shared.convert(Prefs.font, toSize: max(Prefs.font.pointSize - 1, 8))) }
    @objc func resetFont(_ sender: Any?) { setFont(Prefs.defaultFont) }

    private func setFont(_ f: NSFont) {
        Prefs.font = f
        editor.applyFont()
        settings.reload()
    }

    @objc func showSettings(_ sender: Any?) { settings.show() }
    @objc func prevTab(_ sender: Any?) { editor.cycle(-1) }

    func windowShouldClose(_ sender: NSWindow) -> Bool { editor.confirmCloseAll() }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        editor.confirmCloseAll() ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ n: Notification) { saveSession(); LSPHub.shared.shutdown() }

    func buildMenu() -> NSMenu {
        let main = NSMenu()
        func item(_ t: String, _ a: Selector, _ k: String, _ m: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = m
            i.tag = tag
            return i
        }
        func sub(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let holder = NSMenuItem()
            holder.submenu = m
            main.addItem(holder)
        }
        let find = #selector(NSResponder.performTextFinderAction(_:))
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recent.submenu = NSMenu(title: "Open Recent")
        recent.submenu?.delegate = self
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!), right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        sub("lide", [
            item("Settings…", #selector(showSettings(_:)), ","),
            .separator(),
            item("Hide lide", #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            item("Quit lide", #selector(NSApplication.terminate(_:)), "q"),
        ])
        sub("File", [
            item("Open File…", #selector(openFile(_:)), "o"),
            item("Open Folder…", #selector(openFolder(_:)), "o", [.command, .option]),
            item("Add Folder to Workspace…", #selector(addFolderToWorkspace(_:)), ""),
            recent,
            item("Open Recent Folder…", #selector(openRecentPalette(_:)), "r", .control),
            .separator(),
            item("Go to File…", #selector(goToFile(_:)), "p"),
            item("Go to Line…", #selector(goToLine(_:)), "g", .control),
            item("Command Palette…", #selector(commandPalette(_:)), "p", [.command, .shift]),
            item("Find in Files…", #selector(findInFiles(_:)), "f", [.command, .shift]),
            item("Replace in Files…", #selector(replaceInFiles(_:)), "h", [.command, .shift]),
            .separator(),
            item("Save", #selector(save(_:)), "s"),
            item("Close Tab", #selector(closeTab(_:)), "w"),
        ])
        sub("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Find…", find, "f", tag: 1),
            item("Find and Replace…", find, "f", [.command, .option], tag: 12),
            item("Find Next", find, "g", tag: 2),
            item("Find Previous", find, "g", [.command, .shift], tag: 3),
            .separator(),
            item("Toggle Comment", #selector(EditorTextView.toggleComment(_:)), "/"),
            item("Move Line Up", #selector(EditorTextView.moveLineUp(_:)), up, .option),
            item("Move Line Down", #selector(EditorTextView.moveLineDown(_:)), down, .option),
            item("Duplicate Line Up", #selector(EditorTextView.duplicateLineUp(_:)), up, [.option, .shift]),
            item("Duplicate Line Down", #selector(EditorTextView.duplicateLineDown(_:)), down, [.option, .shift]),
            item("Format Document", #selector(formatDocument(_:)), "f", [.option, .shift]),
            item("Quick Fix…", #selector(quickFix(_:)), "."),
            item("Revert Change", #selector(revertChange(_:)), "z", [.command, .option]),
            .separator(),
            item("Add Next Occurrence", #selector(EditorTextView.addNextOccurrence(_:)), "d"),
            item("Select All Occurrences", #selector(EditorTextView.selectAllOccurrences(_:)), "l", [.command, .shift]),
            item("Expand Selection", #selector(EditorTextView.expandSelection(_:)), right, [.control, .shift, .command]),
            item("Shrink Selection", #selector(EditorTextView.shrinkSelection(_:)), left, [.control, .shift, .command]),
        ])
        func fkey(_ k: Int) -> String { String(UnicodeScalar(k)!) }
        let icons = NSMenuItem(title: "File Icons", action: nil, keyEquivalent: "")
        icons.submenu = NSMenu(title: "File Icons")
        for t in IconTheme.allCases {
            let i = NSMenuItem(title: t.rawValue, action: #selector(setIconTheme(_:)), keyEquivalent: "")
            i.representedObject = t.rawValue
            icons.submenu?.addItem(i)
        }
        sub("View", [
            icons,
            .separator(),
            item("Font…", #selector(showFonts(_:)), ""), // Cmd-T is project symbols, as in VS Code
            item("Bigger", #selector(biggerFont(_:)), "="),
            item("Smaller", #selector(smallerFont(_:)), "-"),
            item("Default Size", #selector(resetFont(_:)), "0"),
            .separator(),
            item("Next Tab", #selector(nextTab(_:)), "}"),
            item("Previous Tab", #selector(prevTab(_:)), "{"),
        ])
        sub("Go", [
            item("Go to Symbol in File…", #selector(goToSymbol(_:)), "o", [.command, .shift]),
            item("Go to Symbol in Project…", #selector(goToProjectSymbol(_:)), "t"),
            item("Find References", #selector(findReferences(_:)), fkey(NSF12FunctionKey), .shift),
            item("Rename Symbol…", #selector(renameSymbol(_:)), fkey(NSF2FunctionKey), []),
            .separator(),
            item("Problems", #selector(showProblems(_:)), "m", [.command, .shift]),
            item("Next Problem", #selector(nextProblem(_:)), fkey(NSF8FunctionKey), []),
            item("Previous Problem", #selector(previousProblem(_:)), fkey(NSF8FunctionKey), .shift),
        ])
        return main
    }
}
