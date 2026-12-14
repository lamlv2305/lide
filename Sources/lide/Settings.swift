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

/// Settings window: sections in a sidebar, each a list of rows (title, note, control), like Zed.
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
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 460), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Settings"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 680, height: 400)

        sidebar.addTableColumn(NSTableColumn(identifier: .init("s")))
        sidebar.headerView = nil
        sidebar.style = .sourceList
        sidebar.rowHeight = 28
        sidebar.dataSource = self
        sidebar.delegate = self
        let side = NSScrollView()
        side.documentView = sidebar
        side.drawsBackground = false
        let bg = NSVisualEffectView()
        bg.material = .sidebar
        bg.blendingMode = .behindWindow

        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = 12
        page.edgeInsets = NSEdgeInsets(top: 20, left: 28, bottom: 20, right: 28)

        let content = NSView()
        for v in [bg, side, page] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        NSLayoutConstraint.activate([
            bg.topAnchor.constraint(equalTo: content.topAnchor), bg.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bg.leadingAnchor.constraint(equalTo: content.leadingAnchor), bg.widthAnchor.constraint(equalToConstant: 200),
            side.topAnchor.constraint(equalTo: content.topAnchor, constant: 10), side.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            side.leadingAnchor.constraint(equalTo: bg.leadingAnchor), side.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            page.topAnchor.constraint(equalTo: content.topAnchor), page.leadingAnchor.constraint(equalTo: bg.trailingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
        ])
        w.contentView = content
        window = w
        sidebar.reloadData()
        sidebar.selectRowIndexes([section.rawValue], byExtendingSelection: false)
        render()
        w.center()
    }

    // MARK: sidebar

    func numberOfRows(in t: NSTableView) -> Int { Section.allCases.count }

    func tableView(_ t: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let s = Section(rawValue: row)!
        let cell = NSTableCellView()
        let icon = NSImageView(image: NSImage(systemSymbolName: s.symbol, accessibilityDescription: nil)!)
        let label = NSTextField(labelWithString: s.title)
        cell.imageView = icon
        cell.textField = label
        let st = NSStackView(views: [icon, label])
        st.spacing = 6
        st.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(st)
        NSLayoutConstraint.activate([
            st.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            st.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ n: Notification) {
        guard let s = Section(rawValue: sidebar.selectedRow) else { return }
        section = s
        render()
    }

    // MARK: pages

    private func render() {
        let title = NSTextField(labelWithString: section.title)
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        var views: [NSView] = [title]
        switch section {
        case .editor: views += editorRows()
        case .appearance:
            let icons = segmented(IconTheme.allCases.map(\.rawValue), IconTheme.allCases.firstIndex(of: Icons.theme) ?? 0, #selector(iconsChanged))
            views += rows([
                row("Dark theme", "Colors when macOS is dark.", themePopUp(dark: true)),
                row("Light theme", "Colors when macOS is light.", themePopUp(dark: false)),
                row("File Icons", "Icon set in the file tree.", icons),
            ])
            let files = NSTextField(wrappingLabelWithString: Themes.fileErrors.isEmpty
                ? "Add Zed (.json), Base16 (.yaml) or Helix (.toml) themes to ~/.config/lide/themes. They show in the lists above."
                : "Theme files not used:\n" + Themes.fileErrors.prefix(10).joined(separator: "\n") + (Themes.fileErrors.count > 10 ? "\nand \(Themes.fileErrors.count - 10) more" : ""))
            files.preferredMaxLayoutWidth = 420
            files.textColor = Themes.fileErrors.isEmpty ? .secondaryLabelColor : .systemRed
            views += [files, NSStackView(views: [NSButton(title: "Open Themes Folder", target: self, action: #selector(openThemes)), NSView()])]
        case .servers: views += serverRows()
        }
        page.setViews(views, in: .top)
        page.setCustomSpacing(18, after: title)
        let inset = page.edgeInsets.left + page.edgeInsets.right
        for v in views { v.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -inset).isActive = true }
    }

    private func editorRows() -> [NSView] {
        let font = Prefs.font, family = font.familyName ?? font.fontName
        let families = NSPopUpButton()
        families.addItems(withTitles: monoFamilies.contains(family) ? monoFamilies : [family] + monoFamilies)
        families.selectItem(withTitle: family)
        families.target = self
        families.action = #selector(familyChanged)
        families.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true

        let size = NSStepper()
        size.minValue = 8
        size.maxValue = 40
        size.integerValue = Int(font.pointSize)
        size.target = self
        size.action = #selector(sizeChanged)
        let sizeBox = NSStackView(views: [NSTextField(labelWithString: "\(Int(font.pointSize)) pt"), size])
        sizeBox.setHuggingPriority(.required, for: .horizontal)

        let heights = NSPopUpButton()
        heights.addItems(withTitles: Self.lineHeights.map { String(format: "%g×", $0) })
        heights.selectItem(at: Self.lineHeights.firstIndex { abs($0 - Prefs.lineHeight) < 0.01 } ?? 2)
        heights.target = self
        heights.action = #selector(lineHeightChanged)

        let tabs = segmented(Self.tabSizes.map(String.init), Self.tabSizes.firstIndex(of: Prefs.tabSize) ?? 1, #selector(tabChanged))

        func toggle(_ on: Bool, _ action: Selector) -> NSSwitch {
            let t = NSSwitch()
            t.state = on ? .on : .off
            t.target = self
            t.action = action
            return t
        }

        return rows([
            row("Font", "Monospaced fonts installed on this Mac.", families),
            row("Font Size", "Also View → Bigger / Smaller (⌘= / ⌘-).", sizeBox),
            row("Line Height", "Space between lines, as a multiple of the font size.", heights),
            row("Tab Size", "Width of a tab, and the indent step when a file shows none.", tabs),
            row("Insert Spaces", "Tab inserts spaces, unless the file is indented with tabs.", toggle(Prefs.insertSpaces, #selector(spacesChanged))),
            row("Detect Indentation", "Guess tabs or spaces and the step from the file.", toggle(Prefs.detectIndentation, #selector(detectChanged))),
            row("Indent Guides", "Thin lines at each indent level.", toggle(Prefs.indentGuides, #selector(guidesChanged))),
            row("Word Wrap", "Wrap long lines at the window edge instead of scrolling sideways.", toggle(Prefs.wordWrap, #selector(wrapChanged))),
            row("Auto Close Brackets", "Typing ( [ { or a quote adds the closing one.", toggle(Prefs.autoClosePairs, #selector(pairsChanged))),
            row("Format on Save", "Ask the language server to format the file when you save.", toggle(Prefs.formatOnSave, #selector(formatChanged))),
            row("Trim Trailing Whitespace", "On save, remove spaces and tabs at line ends (not in Markdown).", toggle(Prefs.trimTrailingWhitespace, #selector(trimChanged))),
            row("Insert Final Newline", "On save, end the file with a line break.", toggle(Prefs.insertFinalNewline, #selector(finalNewlineChanged))),
        ])
    }

    private func serverRows() -> [NSView] {
        let note = NSTextField(wrappingLabelWithString: "lide finds language servers on your shell PATH; without one, a file gets basic colors only. Install a missing one in a terminal, then click Check Again.")
        note.preferredMaxLayoutWidth = 420
        note.textColor = .secondaryLabelColor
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
                let cmd = NSTextField(labelWithString: s.install)
                cmd.isSelectable = true
                cmd.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                let copy = NSButton(title: "Copy", target: self, action: #selector(copyInstall(_:)))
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
        let user = NSTextField(wrappingLabelWithString: UserServers.error.map { "servers.json is not used: \($0)." }
            ?? "Add servers for other file types (Protobuf, Kotlin…) or replace a built-in one in ~/.config/lide/servers.json.")
        user.preferredMaxLayoutWidth = 420
        user.textColor = UserServers.error == nil ? .secondaryLabelColor : .systemRed
        let again = NSButton(title: "Check Again", target: self, action: #selector(recheck))
        let edit = NSButton(title: "Edit servers.json", target: self, action: #selector(editServers))
        let footer = NSStackView(views: [again, edit, NSView()])
        return [note] + rows(list) + [user, footer]
    }

    /// Rows with a line between them.
    private func rows(_ rs: [NSView]) -> [NSView] {
        rs.enumerated().flatMap { i, r -> [NSView] in
            guard i > 0 else { return [r] }
            let line = NSBox()
            line.boxType = .separator
            return [line, r]
        }
    }

    private func row(_ title: String, _ note: String, _ control: NSView?, icon: NSView? = nil, extra: [NSView] = []) -> NSView {
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 13, weight: .medium)
        let n = NSTextField(labelWithString: note)
        n.font = .systemFont(ofSize: 11)
        n.textColor = .secondaryLabelColor
        n.isSelectable = true
        n.lineBreakMode = .byTruncatingMiddle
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
        r.spacing = 10
        return r
    }

    private func themePopUp(dark: Bool) -> NSPopUpButton {
        let p = NSPopUpButton()
        p.addItems(withTitles: Themes.names(dark: dark))
        p.selectItem(withTitle: Themes.named(dark ? Themes.dark : Themes.light, dark: dark).name) // the theme in use, also when a picked file is gone
        p.tag = dark ? 1 : 0
        p.target = self
        p.action = #selector(themeChanged)
        return p
    }

    private func segmented(_ labels: [String], _ selected: Int, _ action: Selector) -> NSSegmentedControl {
        let c = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: self, action: action)
        c.selectedSegment = selected
        return c
    }

    // MARK: actions

    private func apply(_ change: () -> Void) {
        change()
        onChange()
        render()
    }

    @objc private func familyChanged(_ p: NSPopUpButton) {
        guard let f = p.titleOfSelectedItem else { return }
        apply { Prefs.font = NSFontManager.shared.convert(Prefs.font, toFamily: f) }
    }

    @objc private func sizeChanged(_ s: NSStepper) { apply { Prefs.font = NSFontManager.shared.convert(Prefs.font, toSize: CGFloat(s.integerValue)) } }
    @objc private func lineHeightChanged(_ p: NSPopUpButton) { apply { Prefs.lineHeight = Self.lineHeights[p.indexOfSelectedItem] } }
    @objc private func tabChanged(_ c: NSSegmentedControl) { apply { Prefs.tabSize = Self.tabSizes[c.selectedSegment] } }
    @objc private func wrapChanged(_ s: NSSwitch) { apply { Prefs.wordWrap = s.state == .on } }
    @objc private func pairsChanged(_ s: NSSwitch) { Prefs.autoClosePairs = s.state == .on }
    @objc private func formatChanged(_ s: NSSwitch) { Prefs.formatOnSave = s.state == .on }
    @objc private func trimChanged(_ s: NSSwitch) { Prefs.trimTrailingWhitespace = s.state == .on }
    @objc private func finalNewlineChanged(_ s: NSSwitch) { Prefs.insertFinalNewline = s.state == .on }
    @objc private func spacesChanged(_ s: NSSwitch) { apply { Prefs.insertSpaces = s.state == .on } }
    @objc private func detectChanged(_ s: NSSwitch) { apply { Prefs.detectIndentation = s.state == .on } }
    @objc private func guidesChanged(_ s: NSSwitch) { apply { Prefs.indentGuides = s.state == .on } }
    @objc private func themeChanged(_ p: NSPopUpButton) {
        guard let n = p.titleOfSelectedItem else { return }
        if p.tag == 1 { Themes.dark = n } else { Themes.light = n }
        onThemeChange()
        render()
    }
    @objc private func iconsChanged(_ c: NSSegmentedControl) { apply { Icons.theme = IconTheme.allCases[c.selectedSegment] } }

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
    func refresh() { if window != nil && (section == .servers || section == .appearance) { render() } }

    @objc private func copyInstall(_ b: NSButton) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(knownServers[b.tag].install, forType: .string)
    }
}
