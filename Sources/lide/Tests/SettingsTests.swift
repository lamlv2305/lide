import AppKit

func settingsSelfTest() {
    let s = SettingsWindow()
    let w = s.prepare(.editor)
    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    func row(_ title: String) -> NSView? { all(w.contentView!).first { $0.identifier?.rawValue.hasPrefix(title + "\n") == true } }
    func control<T: NSView>(_ title: String, _ t: T.Type) -> T? { row(title).flatMap { all($0).compactMap { $0 as? T }.first } }

    // each control changes its setting, and stays on the page (focus is kept)
    guard let wrap = control("Word wrap", Toggle.self) else { preconditionFailure("word wrap switch") }
    let was = Prefs.wordWrap
    _ = wrap.accessibilityPerformPress()
    precondition(Prefs.wordWrap == !was && wrap.isOn == !was && wrap.window === w, "switch sets the pref, page not rebuilt")
    _ = wrap.accessibilityPerformPress()
    precondition(Prefs.wordWrap == was, "switch back")
    guard let size = control("Font size", NumberStepper.self) else { preconditionFailure("font size box") }
    let pt = Int(Prefs.font.pointSize)
    _ = size.accessibilityPerformIncrement()
    precondition(Int(Prefs.font.pointSize) == min(pt + 1, 40) && size.window === w, "number box sets the size")
    _ = size.accessibilityPerformDecrement()
    precondition(Int(Prefs.font.pointSize) == pt, "and back")
    guard let tabs = control("Tab size", Segments.self) else { preconditionFailure("tab size segments") }
    let tab = Prefs.tabSize
    tabs.selected = 0; tabs.fire()
    precondition(Prefs.tabSize == 2, "segments set the tab size")
    Prefs.tabSize = tab

    // search: rows from every section; none; cleared goes back to the section
    s.search("wrap")
    precondition(row("Word wrap") != nil && row("Font size") == nil, "search lists matching rows only")
    s.search("dark theme")
    precondition(row("Dark theme") != nil && row("Light theme") == nil, "search reaches other sections, every word must match")
    s.search("zzzz")
    precondition(all(w.contentView!).compactMap { $0 as? SettingsCard }.isEmpty, "no match: no cards")
    s.search("")
    precondition(s.section == .editor && row("Font size") != nil, "cleared: back to the section")
    w.close()
    print("settings selftest ok")
}

func serversSelfTest() {
    for (s, langs) in LanguagePack.allServers {
        precondition(!langs.isEmpty && !s.cmd.contains("/") && s.url.hasPrefix("https://"), "\(s.cmd): official https link")
    }
    precondition(serverDirs.allSatisfy { $0.hasPrefix("/") }, "extra server folders are absolute")

    // a picked file: absolute, runnable, outside the project (real path)
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("lide-servers-\(getpid())").resolvingSymlinksInPath()
    let root = tmp.appendingPathComponent("proj"), inside = root.appendingPathComponent("bin/fake-ls")
    try? fm.createDirectory(at: inside.deletingLastPathComponent(), withIntermediateDirectories: true)
    fm.createFile(atPath: inside.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    let link = tmp.appendingPathComponent("outside-link")
    try? fm.createSymbolicLink(at: link, withDestinationURL: inside)
    defer { try? fm.removeItem(at: tmp) }
    precondition(ServerPaths.problem("bin/sh", root: nil) != nil, "relative path refused")
    precondition(ServerPaths.problem("/etc/hosts", root: nil) != nil, "not runnable refused")
    precondition(ServerPaths.problem("/bin", root: nil) != nil, "a folder refused")
    precondition(ServerPaths.problem("/bin/sh", root: root) == nil, "a runnable file outside the project is fine")
    precondition(ServerPaths.problem(inside.path, root: root) != nil, "a file inside the project is refused")
    precondition(ServerPaths.problem(link.path, root: root) != nil, "a link into the project is refused (real path)")

    // the pick wins over PATH, and is dropped when it turns unusable
    let savedRoot = LSPHub.shared.root
    ServerPaths.set("gopls", "/bin/sh")
    precondition(LSPHub.shared.find("gopls") == "/bin/sh", "the chosen file is used")
    LSPHub.shared.root = tmp
    ServerPaths.set("gopls", link.path) // stored some other way, now inside the open project
    LSPHub.shared.root = root
    precondition(LSPHub.shared.find("gopls") != link.path, "a chosen file inside the open project is not used")
    LSPHub.shared.root = savedRoot
    ServerPaths.set("gopls", nil)

    // Settings: Install Guide opens the official page, Choose… stores the pick (sinks, no panel, no browser)
    var opened: [URL] = []
    let (o, p) = (SettingsWindow.openURL, SettingsWindow.pickFile)
    SettingsWindow.openURL = { opened.append($0) }
    defer { SettingsWindow.openURL = o; SettingsWindow.pickFile = p }
    let s = SettingsWindow()
    let w = s.prepare(.servers)
    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    let buttons = all(w.contentView!).compactMap { $0 as? OutlineButton }
    if let guide = buttons.first(where: { $0.title == "Guide" }) {
        guide.performClick(nil)
        precondition(opened.count == 1 && opened[0].scheme == "https", "Guide opens the official https page: \(opened)")
    }
    guard let choose = buttons.first(where: { $0.title == "Choose…" }) else { preconditionFailure("a Choose… button") }
    let cmd = LanguagePack.allServers[choose.tag].spec.cmd
    SettingsWindow.pickFile = { _, done in done("/bin/sh") }
    var changed: String?
    s.onServerChange = { changed = $0 }
    choose.performClick(nil)
    precondition(ServerPaths.get(cmd) == "/bin/sh", "Choose… stores the picked file for \(cmd)")
    precondition(changed == cmd, "Choose… restarts \(cmd) for its open files, got \(changed ?? "nothing")")
    ServerPaths.set(cmd, nil)
    w.close()
    serverAfterPathSelfTest(tmp)
    multiRootSelfTest()
    gitWorkspaceSelfTest()
    print("servers selftest ok")
}

/// A Python file opened before PATH is known gets the first installed server once it is, not the first one listed.
private func serverAfterPathSelfTest(_ tmp: URL) {
    let hub = LSPHub.shared, defaults = UserDefaults.standard, key = "lide.trustedRoots"
    let first = "basedpyright-langserver", second = "pyright-langserver"
    let savedTrust = defaults.object(forKey: key), savedRoot = hub.root, savedBench = Bench.active
    Bench.active = false // the self-test runs with LSP off
    let dir = tmp.appendingPathComponent("py"), fake = tmp.appendingPathComponent("fake-pyright")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: fake.path, contents: Data("#!/bin/sh\nexit 0\n".utf8), attributes: [.posixPermissions: 0o755])
    let src = dir.appendingPathComponent("a.py")
    try? "x = 1\n".write(to: src, atomically: true, encoding: .utf8)
    func restore() {
        hub.shutdown(); hub.root = savedRoot; ServerPaths.set(second, nil); Bench.active = savedBench
        if let s = savedTrust { defaults.set(s, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
    hub.root = dir
    guard LSPHub.trust(dir) else { restore(); preconditionFailure("trust the temp root") }
    let area = EditorArea()
    area.open(src) // PATH not resolved yet in --selftest: the attach waits
    let loaded = Date(timeIntervalSinceNow: 5)
    while !(area.current?.loaded ?? false) && Date() < loaded { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    ServerPaths.set(second, fake.path) // "installed" after the file was opened
    var resolved = false
    hub.resolvePath { resolved = true }
    let end = Date(timeIntervalSinceNow: 20)
    while !resolved && Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    let skipped = hub.find(first) != nil, statuses = hub.statuses
    restore() // before any precondition: a failed check must not leave the temp root trusted
    if skipped { print("server after PATH: SKIPPED (\(first) is installed)"); return }
    precondition(resolved, "PATH resolved")
    precondition(statuses[first] == nil && statuses[second] != nil,
                 "after PATH is known the installed \(second) starts, not the listed-first \(first): \(statuses)")
}

/// Two open folders: each needs its own trust, and neither one's folders can supply a server or a PATH entry.
func multiRootSelfTest() {
    let fm = FileManager.default, hub = LSPHub.shared
    let tmp = fm.temporaryDirectory.appendingPathComponent("lide-multiroot-\(getpid())").resolvingSymlinksInPath()
    let a = tmp.appendingPathComponent("a"), b = tmp.appendingPathComponent("b"), nested = a.appendingPathComponent("inner")
    let binB = b.appendingPathComponent("bin"), exeB = binB.appendingPathComponent("fake-ls")
    try? fm.createDirectory(at: binB, withIntermediateDirectories: true)
    try? fm.createDirectory(at: nested, withIntermediateDirectories: true)
    fm.createFile(atPath: exeB.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    let savedRoots = hub.roots
    defer { hub.roots = savedRoots; try? fm.removeItem(at: tmp) }

    precondition(sanitizePath([binB.path, "/usr/bin"], roots: [a, b]) == ["/usr/bin"], "a bin folder inside the second open folder is dropped from PATH")
    precondition(ServerPaths.problem(exeB.path, roots: [a, b]) != nil, "a server inside the second open folder is refused")
    precondition(ServerPaths.problem(exeB.path, roots: [a]) == nil, "the same file is fine when that folder is not open")

    hub.roots = [a, b, nested]
    precondition(hub.folder(for: b.appendingPathComponent("x.go")) == b && hub.folder(for: a.appendingPathComponent("x.go")) == a, "each file maps to its folder")
    precondition(hub.folder(for: nested.appendingPathComponent("x.go")) == nested, "nested folders: the deepest wins")
    precondition(hub.folder(for: URL(fileURLWithPath: "/etc/hosts")) == nil, "a file in no open folder has none")
    LSPHub.trustForThisRun(a) // not saved: the user's trusted folders stay as they are
    precondition(hub.allowed(a.appendingPathComponent("x.go")), "a file in the trusted folder gets a server")
    precondition(!hub.allowed(b.appendingPathComponent("x.go")), "trusting one open folder does not trust another")
    LSPHub.trustForThisRun(b)
    let c = tmp.appendingPathComponent("c")
    try? fm.createDirectory(at: c, withIntermediateDirectories: true)
    hub.roots = [c, b] // the first folder is not trusted: b's files check b's own trust, not the first folder's
    precondition(hub.allowed(b.appendingPathComponent("x.go")) && !hub.allowed(c.appendingPathComponent("x.go")), "trust is per folder, whichever is first")

    // one server per folder: files of a folder share it, another folder gets its own
    let fake = tmp.appendingPathComponent("fake-gopls") // outside both folders; stays up, never answers
    fm.createFile(atPath: fake.path, contents: Data("#!/bin/sh\nexec sleep 30\n".utf8), attributes: [.posixPermissions: 0o755])
    let savedBench = Bench.active, savedPick = ServerPaths.get("gopls")
    Bench.active = false
    ServerPaths.set("gopls", fake.path)
    defer { hub.shutdown(); Bench.active = savedBench; ServerPaths.set("gopls", savedPick) }
    func spin(_ s: Double, until ok: () -> Bool) { let end = Date(timeIntervalSinceNow: s); while !ok() && Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) } }
    var resolved = false
    hub.resolvePath { resolved = true }
    spin(20) { resolved }
    hub.reset(roots: [a, b])
    let files = [a.appendingPathComponent("x.go"), b.appendingPathComponent("y.go"), a.appendingPathComponent("z.go")]
    for f in files { try? "package p\n".write(to: f, atomically: true, encoding: .utf8) }
    let area = EditorArea()
    let docs = files.compactMap { area.open($0) }
    spin(5) { docs.count == 3 && docs.allSatisfy { $0.lsp != nil } }
    precondition(docs.count == 3 && docs.allSatisfy { $0.lsp != nil }, "every file got a server")
    precondition(docs[0].lsp === docs[2].lsp && docs[0].lsp !== docs[1].lsp, "one server per folder: a's files share one, b has its own")
}
