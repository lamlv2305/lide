import AppKit

// Right-click menu of the project tree: Reveal in Finder, Find in Folder, New File/Folder, Rename, Move to Trash, Open in Terminal.

var promptSink: ((_ message: String, _ value: String) -> String?)? // tests answer name prompts here
var trashSink: ((URL) -> Void)? // tests: never fill the user's Trash

extension AppDelegate {
    /// Items for a row of the tree (a file or folder), or for the empty area (the project folder).
    func treeMenuItems(_ url: URL, isDir: Bool) -> [NSMenuItem] {
        let dir = isDir ? url : url.deletingLastPathComponent()
        var items: [NSMenuItem] = [
            ActionItem("New File…") { [weak self] in self?.newItem(in: dir, folder: false) },
            ActionItem("New Folder…") { [weak self] in self?.newItem(in: dir, folder: true) },
            .separator(),
            ActionItem("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) },
            ActionItem("Open in Terminal") { openInTerminal(dir) },
        ]
        if isDir { items.append(ActionItem("Find in Folder…") { [weak self] in self?.findInFolder(url) }) }
        let isFolderRow = workspace.contains { $0.standardizedFileURL.path == url.standardizedFileURL.path }
        if !isFolderRow { // an open folder itself is not renamed or trashed from here
            items += [.separator(),
                      ActionItem("Rename…") { [weak self] in self?.renameItem(url) },
                      ActionItem("Move to Trash") { [weak self] in self?.trashItem(url) }]
        }
        items += [.separator(), ActionItem("Add Folder to Workspace…") { [weak self] in self?.addFolderToWorkspace(nil) }]
        if isFolderRow && !LSPHub.isTrusted(url) { items.append(ActionItem("Trust Folder…") { [weak self] in self?.trustWorkspace(url) }) } // a folder with no open file
        if isFolderRow && workspace.count > 1 { items.append(ActionItem("Remove Folder from Workspace") { [weak self] in self?.removeFolder(url) }) }
        return items
    }

    func findInFolder(_ url: URL) { search.show(.text, over: window, scope: url) }

    /// "" or a name with "/" or "." / ".." or one that is taken: why it can't be used, else nil.
    private func badName(_ name: String, in dir: URL, renaming old: String? = nil) -> String? {
        if name.isEmpty || name == "." || name == ".." || name.contains("/") || name.contains(":") { return "\"\(name)\" is not a valid name." }
        let caseOnly = old.map { $0.lowercased() == name.lowercased() } ?? false // a.go -> A.go: the same file on a case-insensitive disk
        if !caseOnly && FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) { return "\"\(name)\" already exists in \(dir.lastPathComponent)." }
        return nil
    }

    private func ask(_ message: String, _ value: String) -> String? {
        if let promptSink { return promptSink(message, value) }
        let a = NSAlert()
        a.messageText = message
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        f.stringValue = value
        a.accessoryView = f
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        DispatchQueue.main.async { // the field has an editor once the alert is up: select the name without its extension
            f.currentEditor()?.selectedRange = NSRange(location: 0, length: ((value as NSString).deletingPathExtension as NSString).length)
        }
        return a.runModal() == .alertFirstButtonReturn ? f.stringValue.trimmingCharacters(in: .whitespaces) : nil
    }

    func newItem(in dir: URL, folder: Bool) {
        guard let name = ask(folder ? "New folder in \(dir.lastPathComponent)" : "New file in \(dir.lastPathComponent)", "") else { return }
        if let why = badName(name, in: dir) { alert(why); return }
        let u = dir.appendingPathComponent(name)
        do {
            if folder { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: false) }
            else { try Data().write(to: u, options: .withoutOverwriting) }
        } catch { alert("Can't create \(name): \(error.localizedDescription)"); return }
        tree.reload(dir)
        git.refresh()
        if !folder { editor.open(u) }
    }

    /// Cmd-N, like VS Code: an untitled tab at once. The first save asks where, starting in the shown file's folder
    /// (inside the project) or the first project folder.
    @objc func newFile(_ sender: Any?) {
        let roots = workspace.map(\.standardizedFileURL.path)
        let c = editor.current
        let here = c?.untitled == true ? c?.saveDir : c?.url.deletingLastPathComponent().standardizedFileURL
        let dir = here.flatMap { h in roots.contains { h.path == $0 || h.path.hasPrefix($0 + "/") } ? h : nil } ?? workspace.first
        editor.newUntitled(saveDir: dir)
    }

    /// Open documents at url or inside it.
    private func docs(under url: URL) -> [Doc] {
        let p = url.standardizedFileURL.path
        return editor.docs.filter { let d = $0.url.standardizedFileURL.path; return d == p || d.hasPrefix(p + "/") }
    }

    func renameItem(_ url: URL) {
        let open = docs(under: url)
        if let d = open.first(where: \.dirty) { alert("Save or close \(d.url.lastPathComponent) before renaming."); return }
        guard let name = ask("Rename \(url.lastPathComponent)", url.lastPathComponent), name != url.lastPathComponent else { return }
        let dir = url.deletingLastPathComponent()
        if let why = badName(name, in: dir, renaming: url.lastPathComponent) { alert(why); return }
        let to = dir.appendingPathComponent(name)
        guard rename(url.path, to.path) == 0 else { alert("Can't rename \(url.lastPathComponent): \(String(cString: strerror(errno)))"); return } // rename(2) also handles a case-only change
        let wasCurrent = editor.current
        let base = url.standardizedFileURL.path
        for d in open { // reopen each at its new path
            let moved = URL(fileURLWithPath: to.standardizedFileURL.path + String(d.url.standardizedFileURL.path.dropFirst(base.count)))
            let show = d === wasCurrent
            editor.close(d)
            editor.open(moved, show: show)
        }
        tree.reload(dir)
        git.refresh()
    }

    func trashItem(_ url: URL) {
        let open = docs(under: url)
        if let d = open.first(where: \.dirty) { alert("Save or close \(d.url.lastPathComponent) before moving it to the Trash."); return }
        do {
            if let trashSink { trashSink(url) } else { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        } catch { alert("Can't move \(url.lastPathComponent) to the Trash: \(error.localizedDescription)"); return }
        open.forEach { editor.close($0) }
        tree.reload(url.deletingLastPathComponent())
        git.refresh()
    }
}

/// Terminal.app at the folder (opened by URL, no shell command).
func openInTerminal(_ dir: URL) {
    guard let term = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
    NSWorkspace.shared.open([dir], withApplicationAt: term, configuration: NSWorkspace.OpenConfiguration())
}

func treeActionsSelfTest() {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("lide-treeactions-\(getpid())").standardizedFileURL
    try? fm.createDirectory(at: tmp.appendingPathComponent("src"), withIntermediateDirectories: true)
    try? "x\n".write(to: tmp.appendingPathComponent("src/a.go"), atomically: true, encoding: .utf8)
    var answers: [String?] = [], alerts: [String] = [], trashed: [URL] = []
    promptSink = { _, _ in answers.isEmpty ? nil : answers.removeFirst() }
    alertSink = { alerts.append($0) }
    trashSink = { trashed.append($0) }
    defer { promptSink = nil; alertSink = nil; trashSink = nil; try? fm.removeItem(at: tmp) }
    let d = AppDelegate()
    d.headless = true
    d.buildWindow()
    d.openRoot(tmp)
    let src = tmp.appendingPathComponent("src")

    // menu: folders get Find in Folder, files do not; the project folder can't be renamed or trashed
    let titles = { (u: URL, dir: Bool) in d.treeMenuItems(u, isDir: dir).map(\.title).filter { !$0.isEmpty } }
    precondition(titles(src, true) == ["New File…", "New Folder…", "Reveal in Finder", "Open in Terminal", "Find in Folder…", "Rename…", "Move to Trash", "Add Folder to Workspace…"], "folder menu: \(titles(src, true))")
    precondition(!titles(src.appendingPathComponent("a.go"), false).contains("Find in Folder…"), "no Find in Folder on a file")
    precondition(!titles(tmp, true).contains("Rename…") && !titles(tmp, true).contains("Move to Trash"), "the project folder is not renamed or trashed")
    precondition(!titles(tmp, true).contains("Remove Folder from Workspace"), "the only folder can't be removed")

    // new file: created, opened; bad names refused
    answers = ["b.go"]; d.newItem(in: src, folder: false)
    precondition(fm.fileExists(atPath: src.appendingPathComponent("b.go").path) && d.editor.current?.url.lastPathComponent == "b.go", "new file created and opened")
    for bad in ["", "..", "x/y", "a.go"] {
        alerts = []; answers = [bad]; d.newItem(in: src, folder: false)
        precondition(alerts.count == 1, "bad name \"\(bad)\" refused: \(alerts)")
    }
    d.newFile(nil) // Cmd-N: untitled tab, nothing on disk; save asks where, starting in the shown file's folder
    let u = d.editor.current!
    precondition(u.untitled && u.url.lastPathComponent == "Untitled-1" && !fm.fileExists(atPath: u.url.path), "Cmd-N: untitled tab")
    d.newFile(nil)
    precondition(d.editor.current?.url.lastPathComponent == "Untitled-2", "second untitled")
    precondition(d.editor.close(d.editor.current!), "empty untitled closes without asking")
    d.editor.show(u)
    u.textView.insertText("package n\n", replacementRange: NSRange(location: 0, length: 0))
    var panelDir: URL?
    EditorArea.savePanelHook = { panelDir = $0.saveDir; return src.appendingPathComponent("n.go") }
    d.editor.saveCurrent()
    EditorArea.savePanelHook = nil
    precondition(panelDir?.standardizedFileURL.path == src.standardizedFileURL.path, "save panel starts in the shown file's folder: \(String(describing: panelDir))")
    precondition(!u.untitled && !u.dirty && u.url.lastPathComponent == "n.go" && u.lang == .go
                 && (try? String(contentsOf: src.appendingPathComponent("n.go"), encoding: .utf8)) == "package n\n", "saved where the panel said")
    _ = d.editor.close(u)
    answers = ["pkg"]; d.newItem(in: src, folder: true)
    var isDir: ObjCBool = false
    precondition(fm.fileExists(atPath: src.appendingPathComponent("pkg").path, isDirectory: &isDir) && isDir.boolValue, "new folder")

    // rename an open file: moved on disk, the tab follows
    let a = src.appendingPathComponent("a.go")
    d.editor.open(a)
    answers = ["c.go"]; d.renameItem(a)
    precondition(!fm.fileExists(atPath: a.path) && fm.fileExists(atPath: src.appendingPathComponent("c.go").path), "renamed on disk")
    precondition(d.editor.docs.map(\.url.lastPathComponent).sorted() == ["b.go", "c.go"] && d.editor.current?.url.lastPathComponent == "c.go", "tab follows: \(d.editor.docs.map(\.url.lastPathComponent))")
    answers = ["C.go"]; d.renameItem(src.appendingPathComponent("c.go"))
    precondition((try? fm.contentsOfDirectory(atPath: src.path))?.contains("C.go") == true && d.editor.current?.url.lastPathComponent == "C.go", "case-only rename")
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }
    }
    // the tree: a new file at the top shows, an expanded folder stays expanded
    let tree = d.tree
    spin(3) { tree.root?.loaded == true }
    guard let srcNode = tree.root?.children.first(where: { $0.url.lastPathComponent == "src" }) else { preconditionFailure("src listed") }
    tree.outline.expandItem(srcNode)
    spin(3) { tree.outline.isItemExpanded(srcNode) }
    precondition(tree.outline.isItemExpanded(srcNode), "src expanded")
    answers = ["top.txt"]; d.newItem(in: tmp, folder: false)
    spin(3) { tree.root?.children.contains { $0.url.lastPathComponent == "top.txt" } == true }
    precondition(tree.root?.children.contains { $0.url.lastPathComponent == "top.txt" } == true, "new file listed")
    precondition(tree.outline.isItemExpanded(srcNode) && tree.root?.children.contains { $0 === srcNode } == true, "src still expanded after a reload")

    // Find in Folder: only hits inside the folder, paths still relative to the root
    if Ripgrep.exe != nil {
        try? "needle\n".write(to: tmp.appendingPathComponent("top.txt"), atomically: true, encoding: .utf8)
        try? "needle\n".write(to: src.appendingPathComponent("b.go"), atomically: true, encoding: .utf8)
        d.findInFolder(src)
        d.search.field.stringValue = "needle"
        d.search.queryChanged()
        spin(5) { !d.search.hits.isEmpty && !d.search.status.stringValue.hasPrefix("searching") }
        precondition(d.search.hits.map(\.path) == ["src/b.go"], "scoped hits: \(d.search.hits.map(\.path))")
        d.search.close()
        d.findInFiles(nil) // src open as a second folder inside tmp: its file is searched twice by rg, listed once
        let was = d.search.folders
        d.search.folders = Folders([tmp, src])
        d.search.queryChanged()
        spin(5) { d.search.hits.count >= 2 && !d.search.status.stringValue.hasPrefix("searching") }
        precondition(d.search.hits.map(\.path).sorted() == ["src/b.go", "\(tmp.lastPathComponent)/top.txt"].sorted(), "nested folder hits once: \(d.search.hits.map(\.path))")
        d.search.folders = was
        d.search.close()
    }

    // a folder with an unsaved file is not renamed or trashed
    d.editor.open(src.appendingPathComponent("C.go"))
    d.editor.current?.textView.insertText("y", replacementRange: NSRange(location: 0, length: 0))
    precondition(d.editor.current?.dirty == true, "dirty")
    alerts = []; answers = ["lib"]; d.renameItem(src)
    precondition(alerts.count == 1 && fm.fileExists(atPath: src.path), "dirty file inside: no rename")
    alerts = []; d.trashItem(src)
    precondition(alerts.count == 1 && trashed.isEmpty, "dirty file inside: no trash")
    d.editor.current?.dirty = false
    // trash: through the sink, tabs inside closed
    d.trashItem(src)
    precondition(trashed == [src] && d.editor.docs.map(\.url.lastPathComponent) == ["top.txt"], "trashed, tabs inside closed: \(d.editor.docs.map(\.url.lastPathComponent))")

    // Find in Folder scopes the search; plain Find in Files does not
    d.findInFolder(src)
    precondition(d.search.scope?.path == src.path && d.search.root?.path == tmp.path, "scoped, root unchanged")
    d.search.close()
    d.findInFiles(nil)
    precondition(d.search.scope == nil, "Find in Files searches everything")
    d.search.close()
    print("tree actions selftest ok")
}
