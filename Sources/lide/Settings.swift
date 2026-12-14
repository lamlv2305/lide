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
        for (i, (s, langs)) in LanguagePack.allServers.enumerated() {
            let what = langs.map(languageName).joined(separator: ", ")
            let exe = checking ? nil : LSPHub.shared.find(s.cmd)
            let picked = ServerPaths.get(s.cmd) != nil
            let icon = NSImageView(image: NSImage(systemSymbolName: checking ? "clock" : exe != nil ? "checkmark.circle.fill" : "xmark.circle.fill", accessibilityDescription: nil)!)
            icon.contentTintColor = checking ? .secondaryLabelColor : exe != nil ? .systemGreen : .systemRed
            func button(_ t: String, _ a: Selector) -> OutlineButton { let b = OutlineButton(t, target: self, action: a); b.tag = i; return b }
            var buttons: [NSView] = []
            var extra: [NSView] = []
            let note: String
            if checking {
                note = "\(what) · checking…"
            } else if let exe {
                note = "\(what) · \(exe)" + (picked ? " (chosen)" : "")
                buttons = picked ? [button("Reset", #selector(resetServer(_:)))] : [button("Choose…", #selector(chooseServer(_:)))]
            } else {
                note = "\(what) · not installed" + (picked ? " (the chosen file is gone)" : "")
                if let cmd = s.install {
                    let l = Self.label(cmd, 11, .regular, Style.dyn { $0.text })
                    l.isSelectable = true
                    l.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                    l.lineBreakMode = .byTruncatingTail // a long command must not widen the window; Copy gets all of it
                    l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                    extra = [l]
                    buttons.append(button("Copy", #selector(copyInstall(_:))))
                }
                buttons += [button("Guide", #selector(openGuide(_:))), button("Choose…", #selector(chooseServer(_:)))]
            }
            let bs = NSStackView(views: buttons)
            bs.spacing = 6
            bs.setHuggingPriority(.required, for: .horizontal)
            bs.setContentCompressionResistancePriority(.required, for: .horizontal)
            list.append(row(s.cmd, note, buttons.isEmpty ? nil : bs, icon: icon, extra: extra))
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
        guard let cmd = LanguagePack.allServers[b.tag].spec.install else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
    }

    /// Opens a link (tests replace it).
    static var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Picks a server file (tests replace it); nil when cancelled.
    static var pickFile: (NSWindow?, @escaping (String?) -> Void) -> Void = { w, done in
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.treatsFilePackagesAsDirectories = true // servers can live inside .app bundles (Xcode)
        p.message = "Choose the language server program"
        if let w { p.beginSheetModal(for: w) { done($0 == .OK ? p.url?.path : nil) } } else { done(p.runModal() == .OK ? p.url?.path : nil) }
    }

    @objc private func openGuide(_ b: NSButton) {
        if let u = URL(string: LanguagePack.allServers[b.tag].spec.url), u.scheme == "https" { Self.openURL(u) }
    }

    @objc private func chooseServer(_ b: NSButton) {
        let cmd = LanguagePack.allServers[b.tag].spec.cmd
        Self.pickFile(window) { [weak self] path in
            guard let self, let path else { return }
            if let why = ServerPaths.problem(path, roots: LSPHub.shared.roots) {
                let a = NSAlert()
                a.messageText = "Can't use this file for \(cmd)"
                a.informativeText = why
                if let w = self.window { a.beginSheetModal(for: w) } else { a.runModal() }
                return
            }
            ServerPaths.set(cmd, path)
            self.render()
            self.onServerChange(cmd)
        }
    }

    @objc private func resetServer(_ b: NSButton) {
        let cmd = LanguagePack.allServers[b.tag].spec.cmd
        ServerPaths.set(cmd, nil)
        render()
        onServerChange(cmd)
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

func serversSelfTest() {
    for (s, langs) in LanguagePack.allServers {
        precondition(!langs.isEmpty && !s.cmd.contains("/") && s.url.hasPrefix("https://"), "\(s.cmd): official https link")
    }
    precondition(serverDirs.allSatisfy { $0.hasPrefix("/") }, "extra server folders are absolute")

    // a picked file: absolute, runnable, outside the project (real path)
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("lide-servers-\(getpid())").resolvingSymlinksInPath()
    let root = tmp.appendingPathComponent("proj"), inside = root.appendingPathComponent("bin/fake-ls")
    try? fm.createDirectory(at: inside.deletingLastPathComponent(), withIntermediateDirectories: true)
    fm.createFile(atPath: inside.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    let link = tmp.appendingPathComponent("outside-link")
    try? fm.createSymbolicLink(at: link, withDestinationURL: inside)
    defer { try? fm.removeItem(at: tmp) }
    precondition(ServerPaths.problem("bin/sh", root: nil) != nil, "relative path refused")
    precondition(ServerPaths.problem("/etc/hosts", root: nil) != nil, "not runnable refused")
    precondition(ServerPaths.problem("/bin", root: nil) != nil, "a folder refused")
    precondition(ServerPaths.problem("/bin/sh", root: root) == nil, "a runnable file outside the project is fine")
    precondition(ServerPaths.problem(inside.path, root: root) != nil, "a file inside the project is refused")
    precondition(ServerPaths.problem(link.path, root: root) != nil, "a link into the project is refused (real path)")

    // the pick wins over PATH, and is dropped when it turns unusable
    let savedRoot = LSPHub.shared.root
    ServerPaths.set("gopls", "/bin/sh")
    precondition(LSPHub.shared.find("gopls") == "/bin/sh", "the chosen file is used")
    LSPHub.shared.root = tmp
    ServerPaths.set("gopls", link.path) // stored some other way, now inside the open project
    LSPHub.shared.root = root
    precondition(LSPHub.shared.find("gopls") != link.path, "a chosen file inside the open project is not used")
    LSPHub.shared.root = savedRoot
    ServerPaths.set("gopls", nil)

    // Settings: Install Guide opens the official page, Choose… stores the pick (sinks, no panel, no browser)
    var opened: [URL] = []
    let (o, p) = (SettingsWindow.openURL, SettingsWindow.pickFile)
    SettingsWindow.openURL = { opened.append($0) }
    defer { SettingsWindow.openURL = o; SettingsWindow.pickFile = p }
    let s = SettingsWindow()
    let w = s.prepare(.servers)
    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    let buttons = all(w.contentView!).compactMap { $0 as? OutlineButton }
    if let guide = buttons.first(where: { $0.title == "Guide" }) {
        guide.performClick(nil)
        precondition(opened.count == 1 && opened[0].scheme == "https", "Guide opens the official https page: \(opened)")
    }
    guard let choose = buttons.first(where: { $0.title == "Choose…" }) else { preconditionFailure("a Choose… button") }
    let cmd = LanguagePack.allServers[choose.tag].spec.cmd
    SettingsWindow.pickFile = { _, done in done("/bin/sh") }
    var changed: String?
    s.onServerChange = { changed = $0 }
    choose.performClick(nil)
    precondition(ServerPaths.get(cmd) == "/bin/sh", "Choose… stores the picked file for \(cmd)")
    precondition(changed == cmd, "Choose… restarts \(cmd) for its open files, got \(changed ?? "nothing")")
    ServerPaths.set(cmd, nil)
    w.close()
    serverAfterPathSelfTest(tmp)
    multiRootSelfTest()
    gitWorkspaceSelfTest()
    print("servers selftest ok")
}

/// A Python file opened before PATH is known gets the first installed server once it is, not the first one listed.
private func serverAfterPathSelfTest(_ tmp: URL) {
    let hub = LSPHub.shared, defaults = UserDefaults.standard, key = "lide.trustedRoots"
    let first = "basedpyright-langserver", second = "pyright-langserver"
    let savedTrust = defaults.object(forKey: key), savedRoot = hub.root, savedBench = Bench.active
    Bench.active = false // the self-test runs with LSP off
    let dir = tmp.appendingPathComponent("py"), fake = tmp.appendingPathComponent("fake-pyright")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: fake.path, contents: Data("#!/bin/sh\nexit 0\n".utf8), attributes: [.posixPermissions: 0o755])
    let src = dir.appendingPathComponent("a.py")
    try? "x = 1\n".write(to: src, atomically: true, encoding: .utf8)
    func restore() {
        hub.shutdown(); hub.root = savedRoot; ServerPaths.set(second, nil); Bench.active = savedBench
        if let s = savedTrust { defaults.set(s, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
    hub.root = dir
    guard LSPHub.trust(dir) else { restore(); preconditionFailure("trust the temp root") }
    let area = EditorArea()
    area.open(src) // PATH not resolved yet in --selftest: the attach waits
    let loaded = Date(timeIntervalSinceNow: 5)
    while !(area.current?.loaded ?? false) && Date() < loaded { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    ServerPaths.set(second, fake.path) // "installed" after the file was opened
    var resolved = false
    hub.resolvePath { resolved = true }
    let end = Date(timeIntervalSinceNow: 20)
    while !resolved && Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    let skipped = hub.find(first) != nil, statuses = hub.statuses
    restore() // before any precondition: a failed check must not leave the temp root trusted
    if skipped { print("server after PATH: SKIPPED (\(first) is installed)"); return }
    precondition(resolved, "PATH resolved")
    precondition(statuses[first] == nil && statuses[second] != nil,
                 "after PATH is known the installed \(second) starts, not the listed-first \(first): \(statuses)")
}

/// Two open folders: each needs its own trust, and neither one's folders can supply a server or a PATH entry.
func multiRootSelfTest() {
    let fm = FileManager.default, hub = LSPHub.shared
    let tmp = fm.temporaryDirectory.appendingPathComponent("lide-multiroot-\(getpid())").resolvingSymlinksInPath()
    let a = tmp.appendingPathComponent("a"), b = tmp.appendingPathComponent("b"), nested = a.appendingPathComponent("inner")
    let binB = b.appendingPathComponent("bin"), exeB = binB.appendingPathComponent("fake-ls")
    try? fm.createDirectory(at: binB, withIntermediateDirectories: true)
    try? fm.createDirectory(at: nested, withIntermediateDirectories: true)
    fm.createFile(atPath: exeB.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    let savedRoots = hub.roots
    defer { hub.roots = savedRoots; try? fm.removeItem(at: tmp) }

    precondition(sanitizePath([binB.path, "/usr/bin"], roots: [a, b]) == ["/usr/bin"], "a bin folder inside the second open folder is dropped from PATH")
    precondition(ServerPaths.problem(exeB.path, roots: [a, b]) != nil, "a server inside the second open folder is refused")
    precondition(ServerPaths.problem(exeB.path, roots: [a]) == nil, "the same file is fine when that folder is not open")

    hub.roots = [a, b, nested]
    precondition(hub.folder(for: b.appendingPathComponent("x.go")) == b && hub.folder(for: a.appendingPathComponent("x.go")) == a, "each file maps to its folder")
    precondition(hub.folder(for: nested.appendingPathComponent("x.go")) == nested, "nested folders: the deepest wins")
    precondition(hub.folder(for: URL(fileURLWithPath: "/etc/hosts")) == nil, "a file in no open folder has none")
    LSPHub.trustForThisRun(a) // not saved: the user's trusted folders stay as they are
    precondition(hub.allowed(a.appendingPathComponent("x.go")), "a file in the trusted folder gets a server")
    precondition(!hub.allowed(b.appendingPathComponent("x.go")), "trusting one open folder does not trust another")
    LSPHub.trustForThisRun(b)
    let c = tmp.appendingPathComponent("c")
    try? fm.createDirectory(at: c, withIntermediateDirectories: true)
    hub.roots = [c, b] // the first folder is not trusted: b's files check b's own trust, not the first folder's
    precondition(hub.allowed(b.appendingPathComponent("x.go")) && !hub.allowed(c.appendingPathComponent("x.go")), "trust is per folder, whichever is first")

    // one server per folder: files of a folder share it, another folder gets its own
    let fake = tmp.appendingPathComponent("fake-gopls") // outside both folders; stays up, never answers
    fm.createFile(atPath: fake.path, contents: Data("#!/bin/sh\nexec sleep 30\n".utf8), attributes: [.posixPermissions: 0o755])
    let savedBench = Bench.active, savedPick = ServerPaths.get("gopls")
    Bench.active = false
    ServerPaths.set("gopls", fake.path)
    defer { hub.shutdown(); Bench.active = savedBench; ServerPaths.set("gopls", savedPick) }
    func spin(_ s: Double, until ok: () -> Bool) { let end = Date(timeIntervalSinceNow: s); while !ok() && Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) } }
    var resolved = false
    hub.resolvePath { resolved = true }
    spin(20) { resolved }
    hub.reset(roots: [a, b])
    let files = [a.appendingPathComponent("x.go"), b.appendingPathComponent("y.go"), a.appendingPathComponent("z.go")]
    for f in files { try? "package p\n".write(to: f, atomically: true, encoding: .utf8) }
    let area = EditorArea()
    let docs = files.compactMap { area.open($0) }
    spin(5) { docs.count == 3 && docs.allSatisfy { $0.lsp != nil } }
    precondition(docs.count == 3 && docs.allSatisfy { $0.lsp != nil }, "every file got a server")
    precondition(docs[0].lsp === docs[2].lsp && docs[0].lsp !== docs[1].lsp, "one server per folder: a's files share one, b has its own")
}
