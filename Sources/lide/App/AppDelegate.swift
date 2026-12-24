import AppKit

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
        ServerSettings.load()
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
            self.editor.pushNav()
            self.editor.open(url)
            if let hit { self.editor.select(line: hit.line, col: hit.col, len: hit.len) }
        }
        editor.gitState = { [weak self] url in self?.git.state(url, isDir: false) }
        editor.onSaved = { [weak self] in
            self?.git.refresh()
            if UserServers.load() { self?.editor.userServersChanged(); self?.settings.refresh() } // servers.json saved
            if ServerSettings.load() { LSPHub.shared.settingsChanged(); self?.settings.refresh() } // a file in ~/.config/lide/lsp saved
        }
        editor.onStatus = { [weak self] in self?.rootView.status.info = $0 }
        SaveTool.onMissing = { [weak self] in self?.rootView.status.flash($0, for: 10) }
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
        settings.onEditServers = { [weak self] in self?.editConfig(UserServers.url, UserServers.example) }
        settings.onEditServerSettings = { [weak self] name in self?.editConfig(ServerSettings.url(name), ServerSettings.defaults[name] ?? "{\n}\n") }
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

    /// Opens a file in ~/.config/lide; a missing one is created with the text first.
    private func editConfig(_ u: URL, _ first: String) {
        if !FileManager.default.fileExists(atPath: u.path) {
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? first.write(to: u, atomically: true, encoding: .utf8)
        }
        editor.open(u)
        window.makeKeyAndOrderFront(nil)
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
        DispatchQueue.main.async { LSPHub.shared.resolvePath(); self.git.refresh(); self.seedDockRecents() } // after the window and file are up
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

    private var launchURLs: [URL] = [] // Finder/Dock opens can arrive before didFinishLaunching

    func application(_ s: NSApplication, open urls: [URL]) {
        if window == nil { launchURLs += urls } else { open(urls) }
    }

    var extraCommands: [(title: String, hint: String, run: () -> Void)] = []

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(setIconTheme(_:)) {
            item.state = (item.representedObject as? String) == Icons.theme.rawValue ? .on : .off
        }
        return true
    }

    func applicationDidBecomeActive(_ n: Notification) { git.refresh(); editor.checkAllDisk() }

    func windowShouldClose(_ sender: NSWindow) -> Bool { editor.confirmCloseAll() }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        editor.confirmCloseAll() ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ n: Notification) { saveSession(); LSPHub.shared.shutdown() }

}
