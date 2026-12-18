import AppKit

extension AppDelegate {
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
}

extension AppDelegate {
    @objc func save(_ sender: Any?) { editor.saveCurrent() }
    @objc func revertChange(_ sender: Any?) { editor.revertAtCaret() }
    @objc func closeTab(_ sender: Any?) { editor.closeCurrent() }
    @objc func nextTab(_ sender: Any?) { editor.cycle(1) }
    @objc func showChanges(_ sender: Any?) { editor.showChanges() }
    @objc func toggleBlame(_ sender: NSMenuItem) {
        Prefs.inlineBlame.toggle()
        sender.state = Prefs.inlineBlame ? .on : .off
        if let d = editor.current { editor.blameSoon(d) }
    }
    @objc func toggleInlayHints(_ sender: NSMenuItem) {
        Prefs.inlayHints.toggle()
        sender.state = Prefs.inlayHints ? .on : .off
        editor.inlayHintsChanged()
    }
    @objc func toggleSplit(_ sender: Any?) { editor.toggleSplit() }
    @objc func fold(_ sender: Any?) { editor.foldAtCaret() }
    @objc func unfold(_ sender: Any?) { editor.unfoldAtCaret() }
    @objc func foldAll(_ sender: Any?) { editor.foldAll() }
    @objc func unfoldAll(_ sender: Any?) { editor.unfoldAll() }
    @objc func goBack(_ sender: Any?) { editor.goBack() }
    @objc func goForward(_ sender: Any?) { editor.goForward() }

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
}
