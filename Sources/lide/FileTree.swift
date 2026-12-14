import AppKit

final class Node {
    let url: URL
    let isDir: Bool
    var children: [Node] = [] // filled off main when the folder is first expanded
    var loaded: Bool
    var loading = false

    init(_ url: URL, _ isDir: Bool) { self.url = url; self.isDir = isDir; loaded = !isDir }

    static func load(_ url: URL) -> [Node] {
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return items
            .filter { ![".git", ".DS_Store"].contains($0.lastPathComponent) }
            .map { Node($0, (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false) }
            .sorted {
                $0.isDir != $1.isDir ? $0.isDir
                    : $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
    }
}

final class TreeCell: NSTableCellView {
    let badge = NSTextField(labelWithString: "")
}

final class FileTree: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    let outline = HoverOutline()
    let scroll: NSScrollView = OverlayScrollView()
    let view = ExplorerPane() // the left pane
    /// The open folders: each is a top row (a click folds it).
    private(set) var roots: [Node] = []
    var root: Node? { roots.first }
    var git: GitWorkspace?
    var onOpen: (URL) -> Void = { _ in }
    var menuItems: (URL, Bool) -> [NSMenuItem] = { _, _ in [] } // right-click: the clicked row, or the project folder

    override init() {
        super.init()
        let col = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.style = .plain
        outline.rowHeight = 22 // VS Code list rows
        outline.indentationPerLevel = 12
        outline.intercellSpacing = .zero
        outline.backgroundColor = Style.dyn { $0.panel }
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.menu = NSMenu()
        outline.menu?.delegate = self
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Style.dyn { $0.panel }
        view.add(scroll)
    }

    func themeChanged() {
        outline.backgroundColor = Style.dyn { $0.panel }
        scroll.backgroundColor = Style.dyn { $0.panel }
        refresh()
    }

    func setRoot(_ url: URL) { setRoots([url]) }

    /// Show these folders as top rows, each listed and expanded once its listing is in.
    func setRoots(_ urls: [URL]) {
        let rs = urls.map { Node($0, true) }
        roots = rs
        outline.reloadData()
        for r in rs {
            load(r) { [weak self] in
                guard let self, self.roots.contains(where: { $0 === r }) else { return }
                self.outline.reloadItem(r, reloadChildren: true)
                self.outline.expandItem(r)
            }
        }
    }
    func isRoot(_ item: Any?) -> Bool { roots.contains { $0 === item as AnyObject } }

    /// One more folder at the bottom; the others keep their expanded rows.
    func addRoot(_ url: URL) {
        let r = Node(url, true)
        roots.append(r)
        outline.insertItems(at: [roots.count - 1], inParent: nil)
        load(r) { [weak self] in
            guard let self, self.roots.contains(where: { $0 === r }) else { return }
            self.outline.reloadItem(r, reloadChildren: true)
            self.outline.expandItem(r)
        }
    }

    func removeRoot(_ url: URL) {
        guard let i = roots.firstIndex(where: { $0.url.standardizedFileURL.path == url.standardizedFileURL.path }) else { return }
        roots.remove(at: i)
        outline.removeItems(at: [i], inParent: nil)
    }

    /// List a folder on a background queue; then runs on main. A second call while loading does nothing.
    private func load(_ n: Node, then: @escaping () -> Void) {
        guard !n.loading else { return }
        n.loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let items = Node.load(n.url)
            DispatchQueue.main.async { n.children = items; n.loaded = true; n.loading = false; then() }
        }
    }

    func outlineView(_ o: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        guard let n = item as? Node, !n.loaded else { return true }
        load(n) { [weak self] in self?.outline.reloadItem(n, reloadChildren: true); self?.outline.expandItem(n) }
        return false // expands once the listing is in
    }

    /// Redraw rows (new icon theme or git status) without collapsing anything.
    func refresh() {
        guard outline.numberOfRows > 0 else { return }
        outline.reloadData(forRowIndexes: IndexSet(0..<outline.numberOfRows), columnIndexes: [0])
    }

    func outlineView(_ o: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { let r = StyledRowView(); r.flat = true; return r }



    // open/closed folder icon
    func outlineViewItemDidExpand(_ n: Notification) { if let item = n.userInfo?["NSObject"] { outline.reloadItem(item) } }
    func outlineViewItemDidCollapse(_ n: Notification) { if let item = n.userInfo?["NSObject"] { outline.reloadItem(item) } }

    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? Node)?.children.count ?? roots.count }
    func outlineView(_ o: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { (item as? Node)?.children[index] ?? roots[index] }
    func outlineView(_ o: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as! Node).isDir }

    func outlineView(_ o: NSOutlineView, viewFor col: NSTableColumn?, item: Any) -> NSView? {
        let n = item as! Node
        let top = isRoot(n) // a folder row: bold caps name, no icon, like VS Code's section header
        let id = NSUserInterfaceItemIdentifier(top ? "folder" : "cell")
        let cell = o.makeView(withIdentifier: id, owner: nil) as? TreeCell ?? makeCell(id, icon: !top)
        cell.textField?.stringValue = top ? n.url.lastPathComponent.uppercased() : n.url.lastPathComponent
        cell.textField?.font = top ? .systemFont(ofSize: 11, weight: .bold) : .systemFont(ofSize: 13)
        cell.imageView?.image = top ? nil : Icons.icon(for: n.url, isDir: n.isDir, expanded: n.isDir && o.isItemExpanded(n))
        let st = git?.state(n.url, isDir: n.isDir)
        let ignored = git?.isIgnored(n.url) ?? false
        cell.textField?.textColor = st?.color ?? (ignored ? Style.dyn { $0.placeholder } : Style.dyn { $0.text })
        cell.imageView?.alphaValue = ignored ? 0.5 : 1
        cell.badge.stringValue = st.map { n.isDir ? "•" : String($0.rawValue) } ?? ""
        cell.badge.textColor = st?.color
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, icon: Bool) -> TreeCell {
        let cell = TreeCell()
        cell.identifier = id
        let iv = NSImageView()
        let tf = ThinLabel(labelWithString: "")
        tf.lineBreakMode = .byTruncatingMiddle
        tf.font = .systemFont(ofSize: 13) // VS Code's list: 13px regular
        let badge = cell.badge
        badge.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        for v in [iv, tf, badge] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        cell.imageView = iv
        cell.textField = tf
        NSLayoutConstraint.activate([
            iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: icon ? 16 : 0), // folder rows: the name starts right after the chevron
            iv.heightAnchor.constraint(equalToConstant: 16),
            tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: icon ? 4 : 0),
            tf.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -4),
            tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            badge.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outline.clickedRow
        if row >= 0, let n = outline.item(atRow: row) as? Node { menuItems(n.url, n.isDir).forEach(menu.addItem) }
        else if let r = root { menuItems(r.url, true).forEach(menu.addItem) } // empty space: the first folder
    }

    /// List dir again after a change made from lide (new, rename, trash). Expanded folders stay expanded.
    func reload(_ dir: URL) {
        let p = dir.standardizedFileURL.path
        func find(_ n: Node) -> Node? {
            if n.url.standardizedFileURL.path == p { return n }
            return n.children.lazy.compactMap(find).first
        }
        let found = roots.compactMap(find) // a nested open folder is also its own top row: refresh each
        if found.count > 1 { found.dropFirst().forEach { reloadNode($0) } }
        guard let n = found.first else { return }
        reloadNode(n)
    }

    private func reloadNode(_ n: Node) {
        guard n.loaded, !n.loading else { return }
        n.loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let fresh = Node.load(n.url)
            DispatchQueue.main.async { [weak self] in
                // keep the Node of every entry that is still there: its children and expanded state survive
                let old = Dictionary(n.children.map { ($0.url.standardizedFileURL.path, $0) }, uniquingKeysWith: { a, _ in a })
                n.children = fresh.map { f in old[f.url.standardizedFileURL.path].flatMap { $0.isDir == f.isDir ? $0 : nil } ?? f }
                n.loading = false
                self?.outline.reloadItem(n, reloadChildren: true)
            }
        }
    }

    @objc private func clicked() {
        let row = outline.clickedRow
        guard row >= 0, let n = outline.item(atRow: row) as? Node else { return }
        if let e = NSApp.currentEvent,
           outline.frameOfOutlineCell(atRow: row).contains(outline.convert(e.locationInWindow, from: nil)) {
            return // the disclosure triangle already toggled it
        }
        if n.isDir {
            outline.isItemExpanded(n) ? outline.collapseItem(n) : outline.expandItem(n)
        } else {
            onOpen(n.url)
        }
    }
}

/// The left pane: just the tree (each open folder is a top row of it).
final class ExplorerPane: StyledView {
    private var content: NSView?
    func add(_ v: NSView) { content = v; addSubview(v); needsLayout = true }
    override func layout() { super.layout(); content?.frame = bounds }
    override func draw(_ dirty: NSRect) { pal.panel.setFill(); bounds.fill() }
}

/// Label drawn without font smoothing (grayscale antialiasing), like VS Code's lists: AppKit's smoothing makes light text on a dark panel look bold.
final class ThinLabel: NSTextField {
    override func draw(_ dirty: NSRect) {
        NSGraphicsContext.current?.cgContext.setShouldSmoothFonts(false)
        super.draw(dirty)
    }
}

