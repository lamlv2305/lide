import AppKit

/// VS Code's activity bar: a 40px icon strip left of the side panel, thin icons.
final class ActivityBar: StyledView {
    enum Item: CaseIterable { case explorer, search, git, settings }
    static let width: CGFloat = 40
    var panelShown = true { didSet { needsDisplay = true } } // the explorer icon is marked while the panel shows
    var gitCount = 0 { didSet { needsDisplay = true } } // changed files, as a badge
    var onClick: (Item, NSRect) -> Void = { _, _ in }
    private var hover: Item?

    private func symbol(_ i: Item) -> String {
        switch i {
        case .explorer: "doc.on.doc"
        case .search: "magnifyingglass"
        case .git: "arrow.triangle.branch"
        case .settings: "gearshape"
        }
    }
    private func tip(_ i: Item) -> String {
        switch i {
        case .explorer: "Explorer"
        case .search: "Find in Files (⇧⌘F)"
        case .git: "Changed Files"
        case .settings: "Settings (⌘,)"
        }
    }
    /// Top items from the top, Settings at the bottom.
    func rect(_ i: Item) -> NSRect {
        let w = Self.width
        if i == .settings { return NSRect(x: 0, y: bounds.height - w, width: w, height: w) }
        return NSRect(x: 0, y: CGFloat(Item.allCases.firstIndex(of: i)!) * w, width: w, height: w)
    }

    override func draw(_ dirty: NSRect) {
        let p = pal
        p.bar.setFill(); bounds.fill()
        p.border.setFill(); NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        for i in Item.allCases {
            let r = rect(i), on = i == .explorer && panelShown
            if on { p.focus.setFill(); NSRect(x: 0, y: r.minY, width: 2, height: r.height).fill() }
            let c = on || hover == i ? p.text : p.muted
            if let img = Style.symbol(symbol(i), 16, c, weight: .light) { // natural size, centered: no stretching
                img.draw(in: NSRect(x: (r.midX - img.size.width / 2).rounded(), y: (r.midY - img.size.height / 2).rounded(), width: img.size.width, height: img.size.height))
            }
            if i == .git && gitCount > 0 {
                let s = gitCount > 99 ? "99+" : "\(gitCount)", f = NSFont.systemFont(ofSize: 8, weight: .semibold)
                let w = max(14, ceil((s as NSString).size(withAttributes: [.font: f]).width) + 6)
                let b = NSRect(x: r.maxX - 5 - w, y: r.maxY - 19, width: w, height: 14)
                p.focus.setFill(); NSBezierPath(roundedRect: b, xRadius: 7, yRadius: 7).fill()
                ShadControl.text(s, 8, .semibold, .white, in: b)
            }
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    private func item(at e: NSEvent) -> Item? { let pt = convert(e.locationInWindow, from: nil); return Item.allCases.first { rect($0).contains(pt) } }
    override func mouseMoved(with e: NSEvent) { let h = item(at: e); if h != hover { hover = h; toolTip = h.map(tip); needsDisplay = true } }
    override func mouseExited(with e: NSEvent) { hover = nil; needsDisplay = true }
    override func mouseDown(with e: NSEvent) { if let i = item(at: e) { onClick(i, rect(i)) } }
}

/// Path of the current file under the tabs (Sources › lide › main.swift). A click lists that folder.
final class Breadcrumbs: StyledView, NSMenuDelegate {
    static let height: CGFloat = 22
    var root: URL? { didSet { needsDisplay = true } }
    var url: URL? { didSet { needsDisplay = true } }
    var onOpen: (URL) -> Void = { _ in }
    private var parts: [(URL, NSRect)] = []

    /// Folders from the project root down to the file; only the file when it is outside the project.
    func chain() -> [URL] {
        guard let url else { return [] }
        let f = url.standardizedFileURL
        guard let r = root?.standardizedFileURL, f.path.hasPrefix(r.path + "/") else { return [f] }
        var out: [URL] = [], u = f
        while u.path != r.path { out.insert(u, at: 0); u = u.deletingLastPathComponent() }
        return out
    }

    override func draw(_ dirty: NSRect) {
        let p = pal, mid = bounds.midY, f = Style.uiSmall
        p.bg.setFill(); bounds.fill()
        var x: CGFloat = 16
        parts = []
        let c = chain()
        for (i, u) in c.enumerated() {
            let last = i == c.count - 1
            if last { Icons.icon(for: u, isDir: false, expanded: false).draw(in: NSRect(x: x, y: mid - 7, width: 14, height: 14)); x += 18 }
            let w = Style.text(u.lastPathComponent, x: x, midY: mid, font: f, color: last ? p.text : p.muted, maxW: max(bounds.width - x - 8, 0))
            parts.append((u, NSRect(x: x - 3, y: 0, width: w + 6, height: bounds.height)))
            x += w
            if !last { Style.symbol("chevron.right", 9, p.muted)?.draw(in: NSRect(x: x + 4, y: mid - 5, width: 10, height: 10)); x += 18 }
        }
    }

    override func mouseDown(with e: NSEvent) {
        let pt = convert(e.locationInWindow, from: nil)
        guard let (u, r) = parts.first(where: { $0.1.contains(pt) }) else { return }
        let m = menu(for: u.deletingLastPathComponent(), mark: u)
        m.popUp(positioning: m.items.first { $0.state == .on }, at: NSPoint(x: r.minX, y: bounds.height), in: self)
    }

    /// The folder's entries, folders first; folders open as submenus when hovered.
    func menu(for dir: URL, mark: URL? = nil) -> NSMenu {
        let m = NSMenu()
        let keys: [URLResourceKey] = [.isDirectoryKey]
        let items = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [])
            .map { ($0, (try? $0.resourceValues(forKeys: Set(keys)))?.isDirectory ?? false) }
            .sorted { $0.1 != $1.1 ? $0.1 : $0.0.lastPathComponent.localizedStandardCompare($1.0.lastPathComponent) == .orderedAscending }
        for (u, isDir) in items.prefix(500) { // ponytail: first 500 entries; a folder that big is better searched (⌘P)
            let it: NSMenuItem
            if isDir {
                it = NSMenuItem(title: u.lastPathComponent, action: nil, keyEquivalent: "")
                let sub = NSMenu(title: u.path) // filled when opened
                sub.delegate = self
                it.submenu = sub
            } else {
                it = ActionItem(u.lastPathComponent) { [weak self] in self?.onOpen(u) }
            }
            it.image = Icons.icon(for: u, isDir: isDir, expanded: false)
            if u.standardizedFileURL == mark?.standardizedFileURL { it.state = .on }
            m.addItem(it)
        }
        if m.items.isEmpty { let e = NSMenuItem(title: "Empty folder", action: nil, keyEquivalent: ""); e.isEnabled = false; m.addItem(e) }
        return m
    }
    func menuNeedsUpdate(_ sub: NSMenu) {
        guard sub.items.isEmpty else { return }
        for it in menu(for: URL(fileURLWithPath: sub.title)).items { it.menu?.removeItem(it); sub.addItem(it) }
    }
}
