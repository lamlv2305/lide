import AppKit

extension AppDelegate {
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
}
