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
        for v in [side, scroll] { v.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(v) }
        NSLayoutConstraint.activate([
            side.topAnchor.constraint(equalTo: content.topAnchor, constant: 48), side.bottomAnchor.constraint(equalTo: content.bottomAnchor),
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

    func tableView(_ t: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { StyledRowView() }

    func tableViewSelectionDidChange(_ n: Notification) {
        guard let s = Section(rawValue: sidebar.selectedRow) else { return }
        section = s
        render()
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
        let sub = Self.label(subtitle, 13, .regular, Style.dyn { $0.muted })
        sub.lineBreakMode = .byWordWrapping
        sub.maximumNumberOfLines = 0
        sub.preferredMaxLayoutWidth = 460
        var views: [NSView] = [Self.label(section.title, 24, .semibold, Style.dyn { $0.text }), sub]
        switch section {
        case .editor: views += editorRows()
        case .appearance:
            let icons = segmented(IconTheme.allCases.map(\.rawValue), IconTheme.allCases.firstIndex(of: Icons.theme) ?? 0, #selector(iconsChanged))
            let folder = NSButton(title: "Open Themes Folder", target: self, action: #selector(openThemes))
            let files = Themes.fileErrors.isEmpty
                ? "Zed (.json), Base16 (.yaml) or Helix (.toml) files in ~/.config/lide/themes show in the lists above."
                : "Not used: " + Themes.fileErrors.prefix(10).joined(separator: "\n") + (Themes.fileErrors.count > 10 ? "\nand \(Themes.fileErrors.count - 10) more" : "")
            views += group("Theme", [
                row("Dark theme", "Colors when macOS is dark.", themePopUp(dark: true)),
                row("Light theme", "Colors when macOS is light.", themePopUp(dark: false)),
                row("Theme files", files, folder, error: !Themes.fileErrors.isEmpty),
            ])
            views += group("Files", [row("File icons", "Icon set in the file tree.", icons)])
        case .servers: views += serverRows()
        }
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

        return group("Font", [
            row("Font", "Monospaced fonts installed on this Mac.", families),
            row("Font Size", "Also View → Bigger / Smaller (⌘= / ⌘-).", sizeBox),
            row("Line Height", "Space between lines, as a multiple of the font size.", heights),
        ]) + group("Indentation", [
            row("Tab Size", "Width of a tab, and the indent step when a file shows none.", tabs),
            row("Insert Spaces", "Tab inserts spaces, unless the file is indented with tabs.", toggle(Prefs.insertSpaces, #selector(spacesChanged))),
            row("Detect Indentation", "Guess tabs or spaces and the step from the file.", toggle(Prefs.detectIndentation, #selector(detectChanged))),
            row("Indent Guides", "Thin lines at each indent level.", toggle(Prefs.indentGuides, #selector(guidesChanged))),
        ]) + group("Editing", [
            row("Word Wrap", "Wrap long lines at the window edge instead of scrolling sideways.", toggle(Prefs.wordWrap, #selector(wrapChanged))),
            row("Auto Close Brackets", "Typing ( [ { or a quote adds the closing one.", toggle(Prefs.autoClosePairs, #selector(pairsChanged))),
        ]) + group("On Save", [
            row("Format on Save", "Ask the language server to format the file when you save.", toggle(Prefs.formatOnSave, #selector(formatChanged))),
            row("Trim Trailing Whitespace", "On save, remove spaces and tabs at line ends (not in Markdown).", toggle(Prefs.trimTrailingWhitespace, #selector(trimChanged))),
            row("Insert Final Newline", "On save, end the file with a line break.", toggle(Prefs.insertFinalNewline, #selector(finalNewlineChanged))),
        ])
    }

    private func serverRows() -> [NSView] {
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
        let again = NSButton(title: "Check Again", target: self, action: #selector(recheck))
        let edit = NSButton(title: "Edit servers.json", target: self, action: #selector(editServers))
        let custom = row("servers.json", UserServers.error.map { "Not used: \($0)." }
            ?? "Add servers for other file types (Protobuf, Kotlin…) or replace a built-in one in ~/.config/lide/servers.json.", edit, error: UserServers.error != nil)
        return group("Installed", list) + group("Custom", [custom]) + [NSStackView(views: [again, NSView()])]
    }

    private func row(_ title: String, _ note: String, _ control: NSView?, icon: NSView? = nil, extra: [NSView] = [], error: Bool = false) -> NSView {
        let t = Self.label(title, 13, .medium, Style.dyn { $0.text })
        let n = Self.label(note, 12, .regular, error ? .systemRed : Style.dyn { $0.muted })
        n.isSelectable = true
        n.lineBreakMode = .byWordWrapping
        n.maximumNumberOfLines = 0
        n.preferredMaxLayoutWidth = 380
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
        r.spacing = 12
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

/// shadcn-style card: rounded, 1px border, rows split by thin lines, theme colors.
final class SettingsCard: StyledView {
    init(_ rows: [NSView]) {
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
