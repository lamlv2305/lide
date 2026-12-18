import AppKit

extension EditorArea {
    // MARK: tabs

    func updateTabs() {
        let names = docs.map { $0.url.lastPathComponent }
        tabBar.tabs = docs.enumerated().map { i, d in
            var name = names[i]
            if names.filter({ $0 == name }).count > 1 { name = d.url.deletingLastPathComponent().lastPathComponent + "/" + name }
            if d.readOnlyReason != nil { name += " (read-only)" }
            return TabItem(title: name, dirty: d.dirty, icon: Icons.icon(for: d.url, isDir: false, expanded: false))
        }
        tabBar.active = docs.firstIndex { $0 === current } ?? -1
        crumbs.url = current?.untitled == true ? nil : current?.url
        crumbsHeight.constant = current == nil ? 0 : Breadcrumbs.height
        onTabs()
    }

    enum CloseWhich: Int { case this, others, right, all }

    func tabMenu(_ d: Doc) -> NSMenu {
        let m = NSMenu()
        for (title, which) in [("Close", CloseWhich.this), ("Close Others", .others), ("Close to the Right", .right), ("Close All", .all)] {
            let item = NSMenuItem(title: title, action: #selector(tabMenuPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = which.rawValue
            item.representedObject = d
            m.addItem(item)
        }
        return m
    }

    @objc private func tabMenuPicked(_ item: NSMenuItem) {
        guard let d = item.representedObject as? Doc, let which = CloseWhich(rawValue: item.tag) else { return }
        closeTabs(which, of: d)
    }

    /// Unsaved tabs still ask; Cancel stops closing the rest.
    func closeTabs(_ which: CloseWhich, of d: Doc) {
        guard let i = docs.firstIndex(where: { $0 === d }) else { return }
        let list: [Doc]
        switch which {
        case .this: list = [d]
        case .others: list = docs.filter { $0 !== d }
        case .right: list = Array(docs[(i + 1)...])
        case .all: list = docs
        }
        for x in list where !close(x) { return }
    }

    func cycle(_ step: Int) {
        guard let c = current, let i = docs.firstIndex(where: { $0 === c }) else { return }
        show(docs[(i + step + docs.count) % docs.count])
    }

    // MARK: save / close

    @discardableResult
    private func save(_ d: Doc) -> Bool {
        guard d.loaded else { alert("\(d.url.lastPathComponent) is still loading."); return false }
        if d.untitled { // first save: pick the place, then it is a normal file (language, colors, server from the name)
            guard let u = pickSaveURL(d) else { return false }
            d.url = u
            d.untitled = false
            watchDisk()
            setLanguage(d, Lang(u))
        }
        if let why = d.readOnlyReason { alert("\(d.url.lastPathComponent) is read-only: \(why). Saving would change the file's bytes."); return false }
        if !d.large { // trailing spaces are a line break in markdown: never trimmed there
            let edits = LineEdit.cleanup(d.ns, trim: Prefs.trimTrailingWhitespace && d.lang != .md, finalNewline: Prefs.insertFinalNewline, eol: d.crlf ? "\r\n" : "\n")
            let sel = d.textView.selectedRange()
            if !edits.isEmpty, applyEdits(d.textView, edits) {
                let a = mapOffset(sel.location, edits, before: true) // the final line break goes after a caret at the end
                d.textView.setSelectedRange(NSRange(location: a, length: max(0, mapOffset(NSMaxRange(sel), edits, before: true) - a)))
            }
        }
        // write through a symlink to the real file, and never over a file that changed on disk since we read it, unless the user says so
        let target = d.url.resolvingSymlinksInPath()
        let now = DiskWrite.stamp(target.path)
        if let was = d.onDisk, let now, now.changed(from: was) {
            let name = d.url.lastPathComponent
            guard DiskWrite.confirm("\(name) changed on disk since you opened it. Overwrite it with the text in the editor?") else { return false }
        }
        do {
            var data = d.hasBOM ? Data([0xEF, 0xBB, 0xBF]) : Data()
            data.append(contentsOf: (d.ns as String).utf8)
            try DiskWrite.writeAtomically(data, to: target, mode: now?.mode)
            d.onDisk = DiskWrite.stamp(target.path)
            d.dirty = false
            updateTabs()
            onSaved()
            return true
        } catch {
            alert("Save failed: \(error.localizedDescription)")
            return false
        }
    }

    static var savePanelHook: ((Doc) -> URL?)? // tests: the panel's answer
    private func pickSaveURL(_ d: Doc) -> URL? {
        if let h = Self.savePanelHook { return h(d) }
        let p = NSSavePanel()
        p.nameFieldStringValue = d.url.lastPathComponent
        p.directoryURL = d.saveDir
        return p.runModal() == .OK ? p.url : nil // a picked file that exists: the panel already asked to replace it
    }

    /// Cmd-N: an empty tab named Untitled-N, nothing written until it is saved.
    /// ponytail: no onScroll repaint like open() sets up; hand-typed files are small, the paint after each edit covers them.
    func newUntitled(saveDir: URL?) {
        var n = 1
        while docs.contains(where: { $0.untitled && $0.url.lastPathComponent == "Untitled-\(n)" }) { n += 1 }
        let d = Doc(url: FileManager.default.temporaryDirectory.appendingPathComponent("Untitled-\(n)"), text: "")
        d.untitled = true
        d.saveDir = saveDir
        d.textView.delegate = self
        wire(d)
        docs.append(d)
        show(d)
    }

    /// With format on save, formats first; a server that takes over 2 s does not hold the save.
    func saveCurrent() {
        guard let c = focused else { return }
        if saveWithTool(c, save: { [weak self, weak c] in if let self, let c { self.save(c) } }) { return } // Biome, Ruff: the project's own rules
        guard Prefs.formatOnSave, canFormat(c) else { save(c); return }
        var saved = false
        let once = { [weak self, weak c] in
            guard !saved, let self, let c else { return }
            saved = true
            self.save(c)
        }
        formatDocument(c, then: once)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: once)
    }
    func applyFont() { docs.forEach { $0.applyFont() }; splitPane?.refresh(); emitStatus() } // tab size and indent shown in the status bar
    func closeCurrent() { if let p = splitPane, p.textView.window?.firstResponder === p.textView { closeSplit() } else if let c = current { close(c) } }

    @discardableResult
    func close(_ d: Doc) -> Bool {
        if d.dirty {
            let a = NSAlert()
            a.messageText = "Save changes to \(d.url.lastPathComponent)?"
            a.addButton(withTitle: "Save")
            a.addButton(withTitle: "Cancel")
            a.addButton(withTitle: "Don't Save")
            switch a.runModal() {
            case .alertFirstButtonReturn: if !save(d) { return false }
            case .alertSecondButtonReturn: return false
            default: break
            }
        }
        guard let i = docs.firstIndex(where: { $0 === d }) else { return true }
        d.cancelled = true
        if let p = splitPane, p.doc === d { p.detach(); splitPane = nil }
        if d === current { closePopups() }
        LSPHub.shared.closed(d)
        docs.remove(at: i)
        watchDisk()
        if d === current {
            current = nil
            host.subviews.forEach { $0.removeFromSuperview() }
            showMap(nil)
            if !docs.isEmpty { show(docs[min(i, docs.count - 1)]); return true }
        }
        updateTabs()
        return true
    }

    /// Returns false if the user cancelled.
    func confirmCloseAll() -> Bool {
        let dirty = docs.filter(\.dirty)
        if dirty.isEmpty { return true }
        let a = NSAlert()
        a.messageText = "Save changes to \(dirty.count) file(s)?"
        a.informativeText = dirty.map { $0.url.lastPathComponent }.joined(separator: ", ")
        a.addButton(withTitle: "Save All")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Discard")
        switch a.runModal() {
        case .alertFirstButtonReturn: return dirty.allSatisfy { save($0) }
        case .alertSecondButtonReturn: return false
        default:
            dirty.forEach { $0.dirty = false }
            return true
        }
    }
}
