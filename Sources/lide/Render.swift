import AppKit

/// lide --render [--restricted] [--home] [--theme-dark <name>] [--theme-light <name>] <dir> <project> [file] (flags anywhere): build the real window offscreen (never shown, no Dock icon, no activation),
/// write main-dark/main-light/palette-dark/commands-dark.png (+ diag/hover/completion when a language server answers) into dir, then exit.
/// --home: home-dark/home-light.png (project as the recent folder), then home-opened-dark.png after clicking it.
/// --folder <dir> (repeatable): add that folder to the window too.
func renderMain(args: [String]) -> Never {
    let usage = "usage: lide --render [--restricted] [--home] [--theme-dark <name>] [--theme-light <name>] <dir> <project> [file]"
    var pos: [String] = []
    var picks: [String: String] = [:] // theme pref -> name, for this run only
    var folders: [URL] = []
    var rest = args.dropFirst()[...]
    while let a = rest.popFirst() {
        if a == "--render" || a == "--restricted" || a == "--home" { continue }
        if a == "--folder" { if let f = rest.popFirst() { folders.append(URL(fileURLWithPath: f).standardizedFileURL) }; continue }
        if a == "--theme-dark" || a == "--theme-light" {
            let dark = a == "--theme-dark"
            guard let n = rest.popFirst(), Themes.all.contains(where: { $0.name == n && $0.dark == dark }) else {
                let names = Themes.all.filter { $0.dark == dark }.map(\.name).joined(separator: ", ")
                FileHandle.standardError.write("\(a) needs one of: \(names)\n".data(using: .utf8)!); exit(2)
            }
            picks[dark ? "themeDark" : "themeLight"] = n
            continue
        }
        if a.hasPrefix("--") { FileHandle.standardError.write("unknown option \(a)\n\(usage)\n".data(using: .utf8)!); exit(2) }
        pos.append(a)
    }
    guard pos.count == 2 || pos.count == 3 else { FileHandle.standardError.write((usage + "\n").data(using: .utf8)!); exit(2) }
    let (dir, project, file) = (pos[0], pos[1], pos.count == 3 ? pos[2] : nil)
    if !picks.isEmpty { // the argument domain is read before the saved prefs and never written, so the user's own pick stays
        let ud = UserDefaults.standard
        ud.setVolatileDomain((ud.volatileDomain(forName: UserDefaults.argumentDomain)).merging(picks) { $1 }, forName: UserDefaults.argumentDomain)
        Style.picks.reload()
    }
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let d = AppDelegate()
    NSApp.delegate = d
    d.headless = true
    NSApp.mainMenu = d.buildMenu()
    d.buildWindow()
    let root = URL(fileURLWithPath: project).standardizedFileURL
    LSPHub.shared.resolvePath()
    if args.contains("--home") { renderHome(d, root: root, dir: dir) }
    d.openRoot(root)
    let restricted = args.contains("--restricted") // render a project nobody trusted: only restricted-dark.png
    if !restricted { LSPHub.trustForThisRun(root) } // a flag the user typed: trusted until exit, not saved
    for f in folders { d.addFolder(f); if !restricted { LSPHub.trustForThisRun(f) } }
    d.git.refresh()
    if let file { d.editor.open(file.hasPrefix("/") ? URL(fileURLWithPath: file) : root.appendingPathComponent(file)) }
    d.window.setFrame(NSRect(x: 0, y: 0, width: 1280, height: 800), display: false)
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    func wait(_ secs: Double, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(secs)
        while !cond() { if Date() > end { return false }; spin(0.02) }
        return true
    }
    func nudge() { // an unshown window never scrolls: ask for colors once (the text already starts right of the gutter)
        guard let doc = d.editor.current else { return }
        doc.scroll.reflectScrolledClipView(doc.scroll.contentView)
    }
    func snap(_ w: NSWindow, _ name: String, dark: Bool) {
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        spin(0.3)
        guard let v = w.contentView?.superview else { return }
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name))
        print("wrote", dir + "/" + name)
    }
    func shot(_ name: String, dark: Bool) {
        d.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        nudge()
        spin(0.5)
        guard let v = d.window.contentView?.superview else { return }
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name))
        print("wrote", dir + "/" + name)
    }
    spin(2) // tree listing, git, file open, highlight
    nudge()
    if restricted {
        if let doc = d.editor.current, case .restricted? = LSPHub.shared.status(for: doc) { d.rootView.status.info.lsp = StatusBar.restricted }
        shot("restricted-dark.png", dark: true)
        exit(0)
    }
    let canDiag = d.editor.current.flatMap { LSPHub.shared.status(for: $0) } != nil // no server for this file type or untrusted: nothing to wait for
    let gotDiag = canDiag && wait(30) { d.rootView.status.info.errors > 0 } // a language server may answer; no server just means no squiggle shots
    spin(0.5)
    shot("main-dark.png", dark: true)
    shot("main-light.png", dark: false)
    d.showFilePalette(query: "ed")
    spin(0.8)
    shot("palette-dark.png", dark: true)
    d.showCommandPalette()
    spin(0.3)
    shot("commands-dark.png", dark: true)
    d.palettes.panel.reset(query: "Editor") // the Editor section with its key hints
    spin(0.2)
    shot("commands-editor-dark.png", dark: true)
    d.palettes.hide()
    if let doc = d.editor.current { // a second, unsaved tab, a selected tree row, a narrow window
        let other = root.appendingPathComponent("README.md")
        if FileManager.default.fileExists(atPath: other.path) { d.editor.open(other); d.editor.show(doc) }
        doc.textView.insertText("", replacementRange: NSRange(location: 0, length: 0)); doc.dirty = true; d.editor.updateTabs()
        d.tree.outline.selectRowIndexes([2], byExtendingSelection: false)
        d.window.setFrame(NSRect(x: 0, y: 0, width: 760, height: 500), display: false)
        spin(0.5)
        shot("states-dark.png", dark: true)
        shot("states-light.png", dark: false)
        d.window.setFrame(NSRect(x: 0, y: 0, width: 1280, height: 800), display: false)
    }
    for (s, name) in [(SettingsWindow.Section.editor, "editor"), (.appearance, "appearance"), (.servers, "servers")] {
        let w = d.settings.prepare(s)
        w.setContentSize(NSSize(width: 820, height: 1100)) // the whole page, not only the first screen
        for dark in name == "appearance" ? [true, false] : [true] { snap(w, "settings-\(name)-\(dark ? "dark" : "light").png", dark: dark) }
    }
    d.settings.search("on save")
    snap(d.settings.window!, "settings-search-dark.png", dark: true)
    d.settings.search("")
    if gotDiag, let doc = d.editor.current {
        let ns = doc.ns
        func at(_ s: String, _ extra: Int = 0) -> Int? {
            let r = ns.range(of: s)
            if r.location == NSNotFound { print("skipped: \"\(s)\" not found in \(doc.url.lastPathComponent)"); return nil }
            return r.location + extra
        }
        if let i = at("= total", 3) { // on the error: message under the squiggle
            d.editor.showHover(at: i)
            _ = wait(10) { d.editor.ui.hover != nil }
            shot("diag-dark.png", dark: true)
            d.editor.closeHover()
        }
        if let i = at("add(1, 2)", 1) {
            d.editor.showHover(at: i)
            _ = wait(10) { d.editor.ui.hover != nil }
            shot("hover-dark.png", dark: true)
            d.editor.closeHover()
        }
        if let i = at("fmt.Pri", 7) {
            doc.textView.setSelectedRange(NSRange(location: i, length: 0))
            d.editor.triggerCompletion()
            _ = wait(10) { d.editor.ui.list != nil }
            shot("completion-dark.png", dark: true)
            d.editor.closeCompletion()
        }
    } else {
        var why = "no open file"
        if let doc = d.editor.current {
            switch LSPHub.shared.status(for: doc) {
            case .restricted?: why = "folder not trusted"
            case .server(.ready)?: why = "the language server ran but reported no errors in this file"
            case .server(let s)?: why = "language server not ready (\(s))"
            case nil: why = "no language server for this file type"
            }
        }
        print("skipped diag/hover/completion shots: \(why)")
    }
    exit(0)
}

/// --render --home: the home screen with the project as its one recent folder, then the window after clicking that row.
private func renderHome(_ d: AppDelegate, root: URL, dir: String) -> Never {
    let suite = "lide-render-home-\(getpid())"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.set([root.path], forKey: "recentRoots")
    d.sessionDefaults = defaults // after headless = true, whose didSet clears it
    d.window.setFrame(NSRect(x: 0, y: 0, width: 1280, height: 800), display: false)
    d.showHome()
    func shot(_ name: String, dark: Bool) {
        d.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let v = d.window.contentView?.superview else { return }
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name))
        print("wrote", dir + "/" + name)
    }
    shot("home-dark.png", dark: true)
    shot("home-light.png", dark: false)
    d.rootView.home.recent.first?.action?()
    RunLoop.main.run(until: Date().addingTimeInterval(1.5)) // tree listing
    shot("home-opened-dark.png", dark: true)
    defaults.removePersistentDomain(forName: suite)
    exit(0)
}
