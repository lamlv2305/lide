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
    let view = ExplorerPane() // header + scroll, the left pane
    var root: Node?
    var git: GitStatus?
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

    func setRoot(_ url: URL) {
        let r = Node(url, true)
        root = r
        view.project = url.lastPathComponent
        outline.reloadData()
        load(r) { [weak self] in if self?.root === r { self?.outline.reloadData() } }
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

    private func node(_ item: Any?) -> Node? { (item as? Node) ?? root }

    // open/closed folder icon
    func outlineViewItemDidExpand(_ n: Notification) { if let item = n.userInfo?["NSObject"] { outline.reloadItem(item) } }
    func outlineViewItemDidCollapse(_ n: Notification) { if let item = n.userInfo?["NSObject"] { outline.reloadItem(item) } }

    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { node(item)?.children.count ?? 0 }
    func outlineView(_ o: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { node(item)!.children[index] }
    func outlineView(_ o: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as! Node).isDir }

    func outlineView(_ o: NSOutlineView, viewFor col: NSTableColumn?, item: Any) -> NSView? {
        let n = item as! Node
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = o.makeView(withIdentifier: id, owner: nil) as? TreeCell ?? makeCell(id)
        cell.textField?.stringValue = n.url.lastPathComponent
        cell.imageView?.image = Icons.icon(for: n.url, isDir: n.isDir, expanded: n.isDir && o.isItemExpanded(n))
        let st = git?.state(n.url, isDir: n.isDir)
        let ignored = git?.isIgnored(n.url) ?? false
        cell.textField?.textColor = st?.color ?? (ignored ? Style.dyn { $0.placeholder } : Style.dyn { $0.text })
        cell.imageView?.alphaValue = ignored ? 0.5 : 1
        cell.badge.stringValue = st.map { n.isDir ? "•" : String($0.rawValue) } ?? ""
        cell.badge.textColor = st?.color
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> TreeCell {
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
            iv.widthAnchor.constraint(equalToConstant: 16),
            iv.heightAnchor.constraint(equalToConstant: 16),
            tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 4),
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
        else if let r = root { menuItems(r.url, true).forEach(menu.addItem) }
    }

    /// List dir again after a change made from lide (new, rename, trash). Expanded folders stay expanded.
    func reload(_ dir: URL) {
        let p = dir.standardizedFileURL.path
        func find(_ n: Node) -> Node? {
            if n.url.standardizedFileURL.path == p { return n }
            return n.children.lazy.compactMap(find).first
        }
        guard let r = root, let n = find(r), n.loaded, !n.loading else { return }
        n.loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let fresh = Node.load(n.url)
            DispatchQueue.main.async { [weak self] in
                // keep the Node of every entry that is still there: its children and expanded state survive
                let old = Dictionary(n.children.map { ($0.url.standardizedFileURL.path, $0) }, uniquingKeysWith: { a, _ in a })
                n.children = fresh.map { f in old[f.url.standardizedFileURL.path].flatMap { $0.isDir == f.isDir ? $0 : nil } ?? f }
                n.loading = false
                self?.outline.reloadItem(n === self?.root ? nil : n, reloadChildren: true)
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

/// The left pane: the folder name as a section header (22px, a click folds the tree), then the tree. No "EXPLORER" title: the activity bar says it.
final class ExplorerPane: StyledView {
    static let sectionH: CGFloat = 22
    var project = "" { didSet { needsDisplay = true } }
    var folded = false { didSet { content?.isHidden = folded; needsDisplay = true } }
    private var content: NSView?

    func add(_ v: NSView) { content = v; addSubview(v); needsLayout = true }

    override func layout() {
        super.layout()
        let top = Self.sectionH
        content?.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
    }

    override func mouseDown(with e: NSEvent) {
        if convert(e.locationInWindow, from: nil).y < Self.sectionH { folded.toggle() } else { super.mouseDown(with: e) }
    }

    override func draw(_ dirty: NSRect) {
        let p = pal
        p.panel.setFill(); bounds.fill()
        let mid = Self.sectionH / 2
        Style.symbol(folded ? "chevron.right" : "chevron.down", 9, p.text, weight: .semibold)?.draw(in: NSRect(x: 6, y: mid - 6, width: 12, height: 12))
        Style.text(project.uppercased(), x: 20, midY: mid, font: .systemFont(ofSize: 11, weight: .bold), color: p.text, maxW: max(bounds.width - 28, 0))
    }
}

/// Label drawn without font smoothing (grayscale antialiasing), like VS Code's lists: AppKit's smoothing makes light text on a dark panel look bold.
final class ThinLabel: NSTextField {
    override func draw(_ dirty: NSRect) {
        NSGraphicsContext.current?.cgContext.setShouldSmoothFonts(false)
        super.draw(dirty)
    }
}

/// A click on the folder header hides the tree; a second click shows it.
func explorerFoldSelfTest() {
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
    let pane = ExplorerPane(frame: w.contentView!.bounds), tree = NSView()
    w.contentView!.addSubview(pane)
    pane.add(tree)
    func click() {
        let e = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 50, y: 300 - ExplorerPane.sectionH / 2), modifierFlags: [], timestamp: 0,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        pane.mouseDown(with: e)
    }
    click()
    precondition(pane.folded && tree.isHidden, "header click folds the tree")
    click()
    precondition(!pane.folded && !tree.isHidden, "second click shows it again")
}
