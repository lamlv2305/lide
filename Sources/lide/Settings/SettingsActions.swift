import AppKit

extension SettingsWindow {
    // MARK: actions

    /// The control already shows the new value: the page is not rebuilt, so it keeps focus.
    private func apply(_ change: () -> Void) {
        change()
        onChange()
    }

    @objc func familyChanged(_ p: NSPopUpButton) {
        guard let f = p.titleOfSelectedItem else { return }
        apply { Prefs.font = NSFontManager.shared.convert(Prefs.font, toFamily: f) }
    }

    @objc func sizeChanged(_ s: NumberStepper) { apply { Prefs.font = NSFontManager.shared.convert(Prefs.font, toSize: CGFloat(s.value)) } }
    @objc func lineHeightChanged(_ p: NSPopUpButton) { apply { Prefs.lineHeight = Self.lineHeights[p.indexOfSelectedItem] } }
    @objc func tabChanged(_ c: Segments) { apply { Prefs.tabSize = Self.tabSizes[c.selected] } }
    @objc func wrapChanged(_ s: Toggle) { apply { Prefs.wordWrap = s.isOn } }
    @objc func pairsChanged(_ s: Toggle) { Prefs.autoClosePairs = s.isOn }
    @objc func formatChanged(_ s: Toggle) { Prefs.formatOnSave = s.isOn }
    @objc func trimChanged(_ s: Toggle) { Prefs.trimTrailingWhitespace = s.isOn }
    @objc func finalNewlineChanged(_ s: Toggle) { Prefs.insertFinalNewline = s.isOn }
    @objc func spacesChanged(_ s: Toggle) { apply { Prefs.insertSpaces = s.isOn } }
    @objc func detectChanged(_ s: Toggle) { apply { Prefs.detectIndentation = s.isOn } }
    @objc func guidesChanged(_ s: Toggle) { apply { Prefs.indentGuides = s.isOn } }
    @objc func themeChanged(_ p: NSPopUpButton) {
        guard let n = p.titleOfSelectedItem else { return }
        if p.tag == 1 { Themes.dark = n } else { Themes.light = n }
        onThemeChange()
    }
    @objc func iconsChanged(_ c: Segments) { apply { Icons.theme = IconTheme.allCases[c.selected] } }

    @objc func recheck() {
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

    @objc func editServers() { onEditServers() }
    @objc func editServerSettings(_ b: NSButton) { ServerSettings.names(LanguagePack.allServers[b.tag].spec.cmd).first.map(onEditServerSettings) }
    @objc func openThemes() { onOpenThemes() }

    /// servers.json or the theme files changed.
    func refresh() { if window != nil && (section == .servers || section == .appearance || !query.isEmpty) { render() } }

    @objc func copyInstall(_ b: NSButton) {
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

    @objc func openGuide(_ b: NSButton) {
        if let u = URL(string: LanguagePack.allServers[b.tag].spec.url), u.scheme == "https" { Self.openURL(u) }
    }

    @objc func chooseServer(_ b: NSButton) {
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

    @objc func resetServer(_ b: NSButton) {
        let cmd = LanguagePack.allServers[b.tag].spec.cmd
        ServerPaths.set(cmd, nil)
        render()
        onServerChange(cmd)
    }
}
