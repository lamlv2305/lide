import AppKit

/// Language servers lide uses, and how to install each one.
struct ServerInfo {
    let cmd: String
    let langs: String
    let install: String
}

let knownServers = [
    ServerInfo(cmd: "gopls", langs: "Go", install: "go install golang.org/x/tools/gopls@latest"),
    ServerInfo(cmd: "rust-analyzer", langs: "Rust", install: "rustup component add rust-analyzer"),
    ServerInfo(cmd: "typescript-language-server", langs: "JavaScript, TypeScript", install: "npm install -g typescript-language-server typescript"),
    ServerInfo(cmd: "yaml-language-server", langs: "YAML", install: "npm install -g yaml-language-server"),
]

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
    var onChange: () -> Void = {} // an editor or appearance setting changed
    var onThemeChange: () -> Void = {} // a theme pick changed: colors only, no font work
    var onEditServers: () -> Void = {}
    var onOpenThemes: () -> Void = {}
    private(set) var window: NSWindow?
    private let sidebar = NSTableView()
    let searchField = NSSearchField()
    private(set) var query = "" // non-empty: the page lists matching rows from every section
    private let page = NSStackView()
    private(set) var section = Section.editor
    private var checking = false
    private static let lineHeights = [1.2, 1.35, 1.5, 1.75, 2.0]
    private static let tabSizes = [2, 4, 8]
    private lazy var monoFamilies: [String] = NSFontManager.shared.availableFontFamilies.filter {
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

    @objc private func searchChanged() {
        query = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        if query.isEmpty { sidebar.selectRowIndexes([section.rawValue], byExtendingSelection: false) } else { sidebar.deselectAll(nil) }
        render()
    }

    /// Search for this text (tests).
    func search(_ q: String) { searchField.stringValue = q; searchChanged() }

    /// A row matches when its title or note holds every word of the query.
    private func matches(_ row: NSView) -> Bool {
        let text = row.identifier?.rawValue.lowercased() ?? ""
        return query.lowercased().split(separator: " ").allSatisfy { text.contains($0) }
    }

    // MARK: pages

    private var subtitle: String {
        switch section {
        case .editor: "Font, indentation, and what happens when you save."
        case .appearance: "Color themes and file icons."
        case .servers: "Errors, hover, completion and go to definition. lide finds servers on your shell PATH; without one, a file gets basic colors only."
        }
    }

    private func render() {
        if !query.isEmpty { return renderSearch() }
        let sub = Self.label(subtitle, 14, .regular, Style.dyn { $0.muted })
        sub.lineBreakMode = .byWordWrapping
        sub.maximumNumberOfLines = 0
        sub.preferredMaxLayoutWidth = 460
        var views: [NSView] = [Self.label(section.title, 22, .semibold, Style.dyn { $0.text }), sub]
        views += groups(section).flatMap { group($0.0, $0.1) }
        if section == .servers { views.append(NSStackView(views: [OutlineButton("Check Again", target: self, action: #selector(recheck)), NSView()])) }
        show(views)
    }

    /// Matching rows from every section, under "Section › Group" headings.
    private func renderSearch() {
        var views: [NSView] = [Self.label("Search", 22, .semibold, Style.dyn { $0.text })]
        var found: [NSView] = []
        for s in Section.allCases {
            for (h, rows) in groups(s) {
                let hit = rows.filter(matches)
                if !hit.isEmpty { found += group(s.title + " › " + h, hit) }
            }
        }
        let n = found.filter { $0 is SettingsCard }.reduce(0) { $0 + (($1 as? SettingsCard)?.rowCount ?? 0) }
        views.append(Self.label(n == 0 ? "No settings match “\(query)”." : "\(n) setting\(n == 1 ? "" : "s") match “\(query)”.", 14, .regular, Style.dyn { $0.muted }))
        show(views + found)
    }

    private func show(_ views: [NSView]) {
        page.setViews(views, in: .top)
        page.setCustomSpacing(4, after: views[0])
        page.setCustomSpacing(16, after: views[1])
        let inset = page.edgeInsets.left + page.edgeInsets.right
        for v in views { v.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -inset).isActive = true }
    }

    static func label(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = .systemFont(ofSize: size, weight: weight)
        t.textColor = color
        return t
    }

    /// A heading and a card holding the rows.
    private func group(_ title: String?, _ rows: [NSView]) -> [NSView] {
        let card = SettingsCard(rows)
        guard let title else { return [card] }
        let h = Self.label(title, 13, .semibold, Style.dyn { $0.text })
        let spacer = NSView()
        spacer.heightAnchor.constraint(equalToConstant: 8).isActive = true
        return [spacer, h, card]
    }

    /// A section's groups: heading and rows.
    private func groups(_ s: Section) -> [(String, [NSView])] {
        switch s {
        case .editor: return editorGroups()
        case .appearance:
            let icons = segmented(IconTheme.allCases.map(\.rawValue), IconTheme.allCases.firstIndex(of: Icons.theme) ?? 0, #selector(iconsChanged))
            let folder = OutlineButton("Open Themes Folder", target: self, action: #selector(openThemes))
            let files = Themes.fileErrors.isEmpty
                ? "Zed (.json), Base16 (.yaml) or Helix (.toml) files in ~/.config/lide/themes show in the lists above."
                : "Not used: " + Themes.fileErrors.prefix(10).joined(separator: "\n") + (Themes.fileErrors.count > 10 ? "\nand \(Themes.fileErrors.count - 10) more" : "")
            return [
                ("Theme", [
                    row("Dark theme", "Colors when macOS is dark.", themePopUp(dark: true)),
                    row("Light theme", "Colors when macOS is light.", themePopUp(dark: false)),
                    row("Theme files", files, folder, error: !Themes.fileErrors.isEmpty),
                ]),
                ("Files", [row("File icons", "Icon set in the file tree.", icons)]),
            ]
        case .servers: return serverGroups()
        }
    }

    private func editorGroups() -> [(String, [NSView])] {
        let font = Prefs.font, family = font.familyName ?? font.fontName
        let families = SelectButton()
        families.addItems(withTitles: monoFamilies.contains(family) ? monoFamilies : [family] + monoFamilies)
        families.selectItem(withTitle: family)
        families.target = self
        families.action = #selector(familyChanged)

        let sizeBox = NumberStepper(Int(font.pointSize), 8...40, target: self, action: #selector(sizeChanged))

        let heights = SelectButton()
        heights.addItems(withTitles: Self.lineHeights.map { String(format: "%g×", $0) })
        heights.selectItem(at: Self.lineHeights.firstIndex { abs($0 - Prefs.lineHeight) < 0.01 } ?? 2)
        heights.target = self
        heights.action = #selector(lineHeightChanged)

        let tabs = segmented(Self.tabSizes.map(String.init), Self.tabSizes.firstIndex(of: Prefs.tabSize) ?? 1, #selector(tabChanged))

        func toggle(_ on: Bool, _ action: Selector) -> Toggle { Toggle(on, target: self, action: action) }

        return [("Font", [
            row("Font family", "Monospaced fonts installed on this Mac.", families),
            row("Font size", "Also View → Bigger / Smaller (⌘= / ⌘-).", sizeBox),
            row("Line height", "Space between lines, as a multiple of the font size.", heights),
        ]), ("Indentation", [
            row("Tab size", "Width of a tab, and the indent step when a file shows none.", tabs),
            row("Insert spaces", "Tab inserts spaces, unless the file is indented with tabs.", toggle(Prefs.insertSpaces, #selector(spacesChanged))),
            row("Detect indentation", "Guess tabs or spaces and the step from the file.", toggle(Prefs.detectIndentation, #selector(detectChanged))),
            row("Indent guides", "Thin lines at each indent level.", toggle(Prefs.indentGuides, #selector(guidesChanged))),
        ]), ("Editing", [
            row("Word wrap", "Wrap long lines at the window edge instead of scrolling sideways.", toggle(Prefs.wordWrap, #selector(wrapChanged))),
            row("Auto close brackets", "Typing ( [ { or a quote adds the closing one.", toggle(Prefs.autoClosePairs, #selector(pairsChanged))),
        ]), ("On save", [
            row("Format on save", "Ask the language server to format the file when you save.", toggle(Prefs.formatOnSave, #selector(formatChanged))),
            row("Trim trailing whitespace", "On save, remove spaces and tabs at line ends (not in Markdown).", toggle(Prefs.trimTrailingWhitespace, #selector(trimChanged))),
            row("Insert final newline", "On save, end the file with a line break.", toggle(Prefs.insertFinalNewline, #selector(finalNewlineChanged))),
        ])]
    }

    private func serverGroups() -> [(String, [NSView])] {
        var list: [NSView] = []
        for (i, s) in knownServers.enumerated() {
            let exe = checking ? nil : LSPHub.shared.find(s.cmd)
            let symbol = checking ? "clock" : exe != nil ? "checkmark.circle.fill" : "xmark.circle.fill"
            let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
            icon.contentTintColor = checking ? .secondaryLabelColor : exe != nil ? .systemGreen : .systemRed
            if checking {
                list.append(row(s.cmd, "\(s.langs) · checking…", nil, icon: icon))
            } else if let exe {
                list.append(row(s.cmd, "\(s.langs) · \(exe)", nil, icon: icon))
            } else {
                let cmd = Self.label(s.install, 11, .regular, Style.dyn { $0.text })
                cmd.isSelectable = true
                cmd.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                let copy = OutlineButton("Copy", target: self, action: #selector(copyInstall(_:)))
                copy.tag = i
                list.append(row(s.cmd, "\(s.langs) · not installed", copy, icon: icon, extra: [cmd]))
            }
        }
        for s in UserServers.list {
            let exe = checking ? nil : LSPHub.shared.find(s.command)
            let icon = NSImageView(image: NSImage(systemSymbolName: checking ? "clock" : exe != nil ? "checkmark.circle.fill" : "xmark.circle.fill", accessibilityDescription: nil)!)
            icon.contentTintColor = checking ? .secondaryLabelColor : exe != nil ? .systemGreen : .systemRed
            let what = (s.name ?? s.languageId) + " (" + s.extensions.map { "." + $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.joined(separator: " ") + ")"
            list.append(row(s.command, "\(what) · " + (checking ? "checking…" : exe ?? "not found"), nil, icon: icon))
        }
        let edit = OutlineButton("Edit servers.json", target: self, action: #selector(editServers))
        let custom = row("servers.json", UserServers.error.map { "Not used: \($0)." }
            ?? "Add servers for other file types (Protobuf, Kotlin…) or replace a built-in one in ~/.config/lide/servers.json.", edit, error: UserServers.error != nil)
        return [("Installed", list), ("Custom", [custom])]
    }

    private func row(_ title: String, _ note: String, _ control: NSView?, icon: NSView? = nil, extra: [NSView] = [], error: Bool = false) -> NSView {
        let t = Self.label(title, 14, .medium, Style.dyn { $0.text })
        let n = Self.label(note, 13, .regular, error ? .systemRed : Style.dyn { $0.muted })
        n.isSelectable = true
        n.lineBreakMode = .byWordWrapping
        n.maximumNumberOfLines = 0
        n.preferredMaxLayoutWidth = 420
        n.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = NSStackView(views: [t, n] + extra)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        text.setHuggingPriority(.defaultLow, for: .horizontal) // the text takes the free space, the control sits at the right
        icon?.setContentHuggingPriority(.required, for: .horizontal)
        control?.setContentHuggingPriority(.required, for: .horizontal)
        let r = NSStackView(views: [icon, text, control].compactMap { $0 })
        r.distribution = .fill
        r.alignment = .centerY
        r.spacing = 24
        r.identifier = NSUserInterfaceItemIdentifier(title + "\n" + note) // for the search
        return r
    }

    private func themePopUp(dark: Bool) -> SelectButton {
        let p = SelectButton()
        p.addItems(withTitles: Themes.names(dark: dark))
        p.selectItem(withTitle: Themes.named(dark ? Themes.dark : Themes.light, dark: dark).name) // the theme in use, also when a picked file is gone
        p.tag = dark ? 1 : 0
        p.target = self
        p.action = #selector(themeChanged)
        p.widthAnchor.constraint(equalToConstant: 180).isActive = true // both theme rows line up
        return p
    }

    private func segmented(_ labels: [String], _ selected: Int, _ action: Selector) -> Segments { Segments(labels, selected, target: self, action: action) }

    // MARK: actions

    /// The control already shows the new value: the page is not rebuilt, so it keeps focus.
    private func apply(_ change: () -> Void) {
        change()
        onChange()
    }

    @objc private func familyChanged(_ p: NSPopUpButton) {
        guard let f = p.titleOfSelectedItem else { return }
        apply { Prefs.font = NSFontManager.shared.convert(Prefs.font, toFamily: f) }
    }

    @objc private func sizeChanged(_ s: NumberStepper) { apply { Prefs.font = NSFontManager.shared.convert(Prefs.font, toSize: CGFloat(s.value)) } }
    @objc private func lineHeightChanged(_ p: NSPopUpButton) { apply { Prefs.lineHeight = Self.lineHeights[p.indexOfSelectedItem] } }
    @objc private func tabChanged(_ c: Segments) { apply { Prefs.tabSize = Self.tabSizes[c.selected] } }
    @objc private func wrapChanged(_ s: Toggle) { apply { Prefs.wordWrap = s.isOn } }
    @objc private func pairsChanged(_ s: Toggle) { Prefs.autoClosePairs = s.isOn }
    @objc private func formatChanged(_ s: Toggle) { Prefs.formatOnSave = s.isOn }
    @objc private func trimChanged(_ s: Toggle) { Prefs.trimTrailingWhitespace = s.isOn }
    @objc private func finalNewlineChanged(_ s: Toggle) { Prefs.insertFinalNewline = s.isOn }
    @objc private func spacesChanged(_ s: Toggle) { apply { Prefs.insertSpaces = s.isOn } }
    @objc private func detectChanged(_ s: Toggle) { apply { Prefs.detectIndentation = s.isOn } }
    @objc private func guidesChanged(_ s: Toggle) { apply { Prefs.indentGuides = s.isOn } }
    @objc private func themeChanged(_ p: NSPopUpButton) {
        guard let n = p.titleOfSelectedItem else { return }
        if p.tag == 1 { Themes.dark = n } else { Themes.light = n }
        onThemeChange()
    }
    @objc private func iconsChanged(_ c: Segments) { apply { Icons.theme = IconTheme.allCases[c.selected] } }

    @objc private func recheck() {
        guard !checking else { return }
        checking = true
        if section == .servers { render() }
        LSPHub.shared.resolvePath { [weak self] in // the login shell's PATH may have changed since launch
            guard let self else { return }
            self.checking = false
            if self.section == .servers { self.render() }
            self.onFound()
        }
    }

    @objc private func editServers() { onEditServers() }
    @objc private func openThemes() { onOpenThemes() }

    /// servers.json or the theme files changed.
    func refresh() { if window != nil && (section == .servers || section == .appearance || !query.isEmpty) { render() } }

    @objc private func copyInstall(_ b: NSButton) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(knownServers[b.tag].install, forType: .string)
    }
}

/// shadcn-style card: rounded, 1px border, rows split by thin lines, theme colors.
final class SettingsCard: StyledView {
    let rowCount: Int
    init(_ rows: [NSView]) {
        rowCount = rows.count
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        for (i, r) in rows.enumerated() {
            if i > 0 {
                let line = SettingsLine()
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            r.translatesAutoresizingMaskIntoConstraints = false
            let pad = NSView()
            pad.addSubview(r)
            NSLayoutConstraint.activate([
                r.topAnchor.constraint(equalTo: pad.topAnchor, constant: 14), r.bottomAnchor.constraint(equalTo: pad.bottomAnchor, constant: -14),
                r.leadingAnchor.constraint(equalTo: pad.leadingAnchor, constant: 16), r.trailingAnchor.constraint(equalTo: pad.trailingAnchor, constant: -16),
            ])
            stack.addArrangedSubview(pad)
            pad.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func restyle() { layer?.backgroundColor = pal.bg.cgColor; layer?.borderColor = pal.border.cgColor }
}

final class SettingsLine: StyledView {
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 1) }
    override func draw(_ dirty: NSRect) { pal.borderVariant.setFill(); bounds.fill() }
}

/// Window background: the panel color, a border right of the sidebar.
final class SettingsBackground: StyledView {
    var sidebarWidth: CGFloat = 200
    override func draw(_ dirty: NSRect) {
        let p = pal
        p.panel.setFill(); bounds.fill() // cards sit on it in the editor bg
        p.border.setFill(); NSRect(x: sidebarWidth, y: 0, width: 1, height: bounds.height).fill()
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

extension NSLayoutConstraint {
    func withPriority(_ p: NSLayoutConstraint.Priority) -> NSLayoutConstraint { priority = p; return self }
}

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
