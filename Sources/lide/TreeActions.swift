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
        if url.standardizedFileURL != search.root?.standardizedFileURL { // the project folder itself is not renamed or trashed from here
            items += [.separator(),
                      ActionItem("Rename…") { [weak self] in self?.renameItem(url) },
                      ActionItem("Move to Trash") { [weak self] in self?.trashItem(url) }]
        }
        return items
    }

    func findInFolder(_ url: URL) { search.show(.text, over: window, scope: url) }

    /// "" or a name with "/" or "." / ".." or one that is taken: why it can't be used, else nil.
    private func badName(_ name: String, in dir: URL) -> String? {
        if name.isEmpty || name == "." || name == ".." || name.contains("/") || name.contains(":") { return "\"\(name)\" is not a valid name." }
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) { return "\"\(name)\" already exists in \(dir.lastPathComponent)." }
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
        f.currentEditor()?.selectedRange = NSRange(location: 0, length: ((value as NSString).deletingPathExtension as NSString).length)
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
        if !folder { editor.open(u) }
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
        if let why = badName(name, in: dir) { alert(why); return }
        let to = dir.appendingPathComponent(name)
        do { try FileManager.default.moveItem(at: url, to: to) } catch { alert("Can't rename \(url.lastPathComponent): \(error.localizedDescription)"); return }
        let wasCurrent = editor.current
        let base = url.standardizedFileURL.path
        for d in open { // reopen each at its new path
            let moved = URL(fileURLWithPath: to.standardizedFileURL.path + String(d.url.standardizedFileURL.path.dropFirst(base.count)))
            let show = d === wasCurrent
            editor.close(d)
            editor.open(moved, show: show)
        }
        tree.reload(dir)
    }

    func trashItem(_ url: URL) {
        let open = docs(under: url)
        if let d = open.first(where: \.dirty) { alert("Save or close \(d.url.lastPathComponent) before moving it to the Trash."); return }
        do {
            if let trashSink { trashSink(url) } else { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        } catch { alert("Can't move \(url.lastPathComponent) to the Trash: \(error.localizedDescription)"); return }
        open.forEach { editor.close($0) }
        tree.reload(url.deletingLastPathComponent())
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
    precondition(titles(src, true) == ["New File…", "New Folder…", "Reveal in Finder", "Open in Terminal", "Find in Folder…", "Rename…", "Move to Trash"], "folder menu: \(titles(src, true))")
    precondition(!titles(src.appendingPathComponent("a.go"), false).contains("Find in Folder…"), "no Find in Folder on a file")
    precondition(!titles(tmp, true).contains("Rename…") && !titles(tmp, true).contains("Move to Trash"), "the project folder is not renamed or trashed")

    // new file: created, opened; bad names refused
    answers = ["b.go"]; d.newItem(in: src, folder: false)
    precondition(fm.fileExists(atPath: src.appendingPathComponent("b.go").path) && d.editor.current?.url.lastPathComponent == "b.go", "new file created and opened")
    for bad in ["", "..", "x/y", "a.go"] {
        alerts = []; answers = [bad]; d.newItem(in: src, folder: false)
        precondition(alerts.count == 1, "bad name \"\(bad)\" refused: \(alerts)")
    }
    answers = ["pkg"]; d.newItem(in: src, folder: true)
    var isDir: ObjCBool = false
    precondition(fm.fileExists(atPath: src.appendingPathComponent("pkg").path, isDirectory: &isDir) && isDir.boolValue, "new folder")

    // rename an open file: moved on disk, the tab follows
    let a = src.appendingPathComponent("a.go")
    d.editor.open(a)
    answers = ["c.go"]; d.renameItem(a)
    precondition(!fm.fileExists(atPath: a.path) && fm.fileExists(atPath: src.appendingPathComponent("c.go").path), "renamed on disk")
    precondition(d.editor.docs.map(\.url.lastPathComponent).sorted() == ["b.go", "c.go"] && d.editor.current?.url.lastPathComponent == "c.go", "tab follows: \(d.editor.docs.map(\.url.lastPathComponent))")
    // a folder with an unsaved file is not renamed or trashed
    d.editor.current?.textView.insertText("y", replacementRange: NSRange(location: 0, length: 0))
    precondition(d.editor.current?.dirty == true, "dirty")
    alerts = []; answers = ["lib"]; d.renameItem(src)
    precondition(alerts.count == 1 && fm.fileExists(atPath: src.path), "dirty file inside: no rename")
    alerts = []; d.trashItem(src)
    precondition(alerts.count == 1 && trashed.isEmpty, "dirty file inside: no trash")
    d.editor.current?.dirty = false
    // trash: through the sink, tabs inside closed
    d.trashItem(src)
    precondition(trashed == [src] && d.editor.docs.isEmpty, "trashed, tabs closed: \(trashed)")

    // Find in Folder scopes the search; plain Find in Files does not
    d.findInFolder(src)
    precondition(d.search.scope?.path == src.path && d.search.root?.path == tmp.path, "scoped, root unchanged")
    d.search.close()
    d.findInFiles(nil)
    precondition(d.search.scope == nil, "Find in Files searches everything")
    d.search.close()
    print("tree actions selftest ok")
}
