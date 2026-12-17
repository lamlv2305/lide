import AppKit

extension SettingsWindow {
    @objc func searchChanged() {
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

    func render() {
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
            row("Format on save", "Format the file when you save: with the project's Biome or Ruff when it has their config (fixes too), else the language server.", toggle(Prefs.formatOnSave, #selector(formatChanged))),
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
            let files = ServerSettings.names(s.cmd)
            if !files.isEmpty { buttons.append(button("Settings", #selector(editServerSettings(_:)))) }
            let bad = files.compactMap { n in ServerSettings.errors[n].map { "\(n).json not used: \($0)" } }
            let bs = NSStackView(views: buttons)
            bs.spacing = 6
            bs.setHuggingPriority(.required, for: .horizontal)
            bs.setContentCompressionResistancePriority(.required, for: .horizontal)
            list.append(row(s.cmd, ([note] + bad).joined(separator: " · "), buttons.isEmpty ? nil : bs, icon: icon, extra: extra, error: !bad.isEmpty))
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
}
