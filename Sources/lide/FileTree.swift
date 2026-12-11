import AppKit

final class Node {
    let url: URL
    let isDir: Bool
    lazy var children: [Node] = Node.load(url) // read a folder only when expanded

    init(_ url: URL, _ isDir: Bool) { self.url = url; self.isDir = isDir }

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

final class FileTree: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let outline = NSOutlineView()
    let scroll: NSScrollView = OverlayScrollView()
    var root: Node?
    var git: GitStatus?
    var onOpen: (URL) -> Void = { _ in }

    override init() {
        super.init()
        let col = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.style = .sourceList
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
    }

    func setRoot(_ url: URL) {
        root = Node(url, true)
        outline.reloadData()
    }

    /// Redraw rows (new icon theme or git status) without collapsing anything.
    func refresh() {
        guard outline.numberOfRows > 0 else { return }
        outline.reloadData(forRowIndexes: IndexSet(0..<outline.numberOfRows), columnIndexes: [0])
    }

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
        cell.textField?.textColor = st?.color ?? (ignored ? Theme.hex(0x8C8C8C) : .labelColor) // VS Code's ignored color
        cell.imageView?.alphaValue = ignored ? 0.5 : 1
        cell.badge.stringValue = st.map { n.isDir ? "•" : String($0.rawValue) } ?? ""
        cell.badge.textColor = st?.color
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> TreeCell {
        let cell = TreeCell()
        cell.identifier = id
        let iv = NSImageView()
        let tf = NSTextField(labelWithString: "")
        tf.lineBreakMode = .byTruncatingMiddle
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
