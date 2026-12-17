import AppKit

/// Settings window: sections in a sidebar, each page a set of cards with rows (title, note, control).
final class SettingsWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    enum Section: Int, CaseIterable {
        case editor, appearance, servers

        var title: String {
            switch self {
            case .editor: "Editor"
            case .appearance: "Appearance"
            case .servers: "Language Servers"
            }
        }

        var symbol: String {
            switch self {
            case .editor: "text.cursor"
            case .appearance: "paintbrush"
            case .servers: "server.rack"
            }
        }
    }

    var onFound: () -> Void = {}
    var onServerChange: (String) -> Void = { _ in } // a server was picked or reset: restart it for its open files
    var onChange: () -> Void = {} // an editor or appearance setting changed
    var onThemeChange: () -> Void = {} // a theme pick changed: colors only, no font work
    var onEditServers: () -> Void = {}
    var onEditServerSettings: (String) -> Void = { _ in } // a file name in ~/.config/lide/lsp (go, typescript…)
    var onOpenThemes: () -> Void = {}
    private(set) var window: NSWindow?
    let sidebar = NSTableView()
    let searchField = NSSearchField()
    var query = "" // non-empty: the page lists matching rows from every section
    let page = NSStackView()
    private(set) var section = Section.editor
    var checking = false
    static let lineHeights = [1.2, 1.35, 1.5, 1.75, 2.0]
    static let tabSizes = [2, 4, 8]
    lazy var monoFamilies: [String] = NSFontManager.shared.availableFontFamilies.filter {
        NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: 12)?.isFixedPitch == true
    }

    func show(_ s: Section? = nil) {
        if window == nil { build() }
        if let s { sidebar.selectRowIndexes([s.rawValue], byExtendingSelection: false) }
        window?.makeKeyAndOrderFront(nil)
        recheck()
    }

    var windowNumber: Int { window?.windowNumber ?? 0 }

    /// --render: the window with this section, built offscreen and never shown.
    func prepare(_ s: Section) -> NSWindow {
        if window == nil { build() }
        sidebar.selectRowIndexes([s.rawValue], byExtendingSelection: false)
        return window!
    }

    /// Redraw the page, e.g. after the font changed from the menu.
    func reload() { if window?.isVisible == true { render() } }

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 580), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Settings"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 700, height: 420)

        sidebar.addTableColumn(NSTableColumn(identifier: .init("s")))
        sidebar.headerView = nil
        sidebar.style = .plain
        sidebar.rowHeight = 32
        sidebar.intercellSpacing = NSSize(width: 0, height: 2)
        sidebar.backgroundColor = .clear
        sidebar.dataSource = self
        sidebar.delegate = self
        let side = NSScrollView()
        side.documentView = sidebar
        side.drawsBackground = false
        searchField.placeholderString = "Search settings"
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.sendsSearchStringImmediately = true
        searchField.controlSize = .large

        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = 8
        page.edgeInsets = NSEdgeInsets(top: 44, left: 32, bottom: 32, right: 32)
        let doc = FlippedView()
        page.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(page)
        let scroll = NSScrollView()
        scroll.documentView = doc
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        doc.translatesAutoresizingMaskIntoConstraints = false

        let content = SettingsBackground()
        content.sidebarWidth = Self.sidebarWidth
        for v in [searchField, side, scroll] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: content.topAnchor, constant: 44),
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14), searchField.widthAnchor.constraint(equalToConstant: Self.sidebarWidth - 28),
            side.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10), side.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            side.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10), side.widthAnchor.constraint(equalToConstant: Self.sidebarWidth - 20),
            scroll.topAnchor.constraint(equalTo: content.topAnchor), scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Self.sidebarWidth + 1), scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            page.topAnchor.constraint(equalTo: doc.topAnchor), page.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            page.centerXAnchor.constraint(equalTo: doc.centerXAnchor), page.widthAnchor.constraint(lessThanOrEqualToConstant: 720),
            page.widthAnchor.constraint(equalTo: doc.widthAnchor).withPriority(.defaultHigh),
        ])
        w.contentView = content
        window = w
        sidebar.reloadData()
        sidebar.selectRowIndexes([section.rawValue], byExtendingSelection: false)
        render()
        w.center()
    }

    private static let sidebarWidth: CGFloat = 210

    // MARK: sidebar

    func numberOfRows(in t: NSTableView) -> Int { Section.allCases.count }

    func tableView(_ t: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let s = Section(rawValue: row)!
        let cell = NSTableCellView()
        let icon = NSImageView(image: NSImage(systemSymbolName: s.symbol, accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        icon.contentTintColor = Style.dyn { $0.muted }
        icon.imageAlignment = .alignCenter
        let label = Self.label(s.title, 13, .medium, Style.dyn { $0.text })
        for v in [icon, label] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        NSLayoutConstraint.activate([ // a fixed icon box: labels line up whatever the symbol's width
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10), icon.widthAnchor.constraint(equalToConstant: 18),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10), label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableView(_ t: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { let r = StyledRowView(); r.subtle = true; return r }

    func tableViewSelectionDidChange(_ n: Notification) {
        guard let s = Section(rawValue: sidebar.selectedRow) else { return }
        section = s
        if !query.isEmpty { query = ""; searchField.stringValue = "" } // picking a section ends the search
        render()
    }

}
