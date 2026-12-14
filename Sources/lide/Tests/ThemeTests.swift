import AppKit

func themeSelfTest() {
    let d = UserDefaults.standard
    d.removeObject(forKey: "themeDark"); d.removeObject(forKey: "themeLight")
    defer { d.removeObject(forKey: "themeDark"); d.removeObject(forKey: "themeLight") }
    let (dk, lt) = (NSAppearance(named: .darkAqua), NSAppearance(named: .aqua))
    func hx(_ c: NSColor) -> String {
        let s = c.usingColorSpace(.sRGB) ?? c
        return [s.redComponent, s.greenComponent, s.blueComponent].map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
    }

    precondition(Themes.builtin.count == 16 && Themes.all.count == 16, "16 themes, none loaded in tests: \(Themes.all.count)")
    precondition(Set(Themes.all.map(\.name)).count == 16, "theme names are unique")
    for p in Themes.builtin {
        precondition(p.dark == (Style.luminance(p.bg) < 0.2), "\(p.name): dark flag matches the background")
        precondition(Style.contrast(p.text, p.bg) >= 4.5, "\(p.name): text/bg \(Style.contrast(p.text, p.bg))")
        precondition(Style.contrast(p.fg, p.bg) >= 4.5 || Themes.bodyExempt.contains(p.name), "\(p.name): fg/bg \(Style.contrast(p.fg, p.bg))")
        precondition(Themes.named(p.name, dark: p.dark).name == p.name, "\(p.name) is found by name")
        precondition(Set(p.syntax.keys) == Set(Style.oneDark.syntax.keys), "\(p.name): every syntax capture has a color")
    }
    let failures = Style.contrastFailures()
    precondition(failures.isEmpty, "contrast: \(failures)")

    // One Dark / One Light are exactly what they were before themes
    precondition(palFingerprint(Style.oneDark) == "dark=1 bg=282c33ff panel=2f343eff bar=3b414dff border=464b57ff borderVariant=363c46ff focus=47679eff text=dce0e5ff fg=acb2beff muted=a9afbcff placeholder=878a98ff accent=74ade8ff selection=74ade83d currentLine=2f343ebf lineNo=4e5a5fff lineNoActive=d0d4daff selectedRow=454a56ff hover=363c46ff searchMatch=74ade866 error=d07277ff warn=dec184ff info=74ade8ff hint=788ca6ff gitAdd=a1c181ff gitMod=dec184ff gitDel=d07277ff attribute=73ade9ff boolean=bf956aff comment=5d636fff constant=dfc184ff constructor=73ade9ff escape=878e98ff function=73ade9ff function.method=73ade9ff keyword=b477cfff label=74ade8ff module=acb2beff namespace=acb2beff number=bf956aff operator=6eb4bfff property=d07277ff punctuation=acb2beff punctuation.bracket=b2b9c6ff string=a1c181ff string.escape=878e98ff string.special=bf956aff tag=74ade8ff type=6eb4bfff variable=acb2beff variable.parameter=acb2beff", "One Dark unchanged: \(palFingerprint(Style.oneDark))")
    precondition(palFingerprint(Style.oneLight) == "dark=0 bg=fafafaff panel=ebebecff bar=dcdcddff border=c9c9caff borderVariant=dfdfe0ff focus=5c78e2ff text=242529ff fg=383a42ff muted=58585aff placeholder=7c7d82ff accent=4560d6ff selection=5c78e23d currentLine=ebebecbf lineNo=a0a1a7ff lineNoActive=383a42ff selectedRow=d0d0d2ff hover=e2e2e3ff searchMatch=5c78e24d error=b8412fff warn=8a6400ff info=3d54c4ff hint=5a6b85ff gitAdd=3f7d34ff gitMod=8a6400ff gitDel=b8412fff attribute=5b79e3ff boolean=ad6e25ff comment=a2a3a7ff constant=c18401ff constructor=5b79e3ff escape=7c7d82ff function=5b79e3ff function.method=5b79e3ff keyword=a449abff label=5c78e2ff module=383a42ff namespace=383a42ff number=ad6e25ff operator=3882b7ff property=d3604fff punctuation=383a42ff punctuation.bracket=4d4f52ff string=649f57ff string.escape=7c7d82ff string.special=ad6e25ff tag=5b79e3ff type=3882b7ff variable=242529ff variable.parameter=383a42ff", "One Light unchanged: \(palFingerprint(Style.oneLight))")

    // prefs
    precondition(Style.pal(dk).name == "Dark Modern" && Style.pal(lt).name == "Light Modern", "default picks")
    Themes.dark = "Dracula"
    precondition(Style.pal(dk).name == "Dracula" && hx(Style.pal(dk).bg) == "282a36", "dark pick follows the setter")
    precondition(Style.pal(lt).name == "Light Modern", "the light pick is untouched")
    Themes.dark = "No Such Theme"
    precondition(Style.pal(dk).name == "Dark Modern", "unknown name falls back to the default")
    Themes.dark = "Solarized Light"
    precondition(Style.pal(dk).name == "Dark Modern", "a light theme in the dark slot falls back")
    d.set("Nord", forKey: "themeDark") // not through the setter
    precondition(Style.pal(dk).name == "Nord", "a direct UserDefaults write is picked up")
    d.set("Gruvbox Light", forKey: "themeLight")
    precondition(Style.pal(lt).name == "Gruvbox Light", "light pick follows a direct write")
    d.removeObject(forKey: "themeDark"); d.removeObject(forKey: "themeLight")
    precondition(Style.pal(dk).name == "Dark Modern" && Style.pal(lt).name == "Light Modern", "removing the keys goes back to the defaults")
    Themes.dark = "One Dark"
    precondition(Style.pal(dk).name == "One Dark", "a saved One Dark pick (the old default) is kept")
    d.removeObject(forKey: "themeDark")
    Style.preview = Themes.monokai
    precondition(Style.pal(dk).name == "Monokai" && Style.pal(lt).name == "Monokai", "preview wins")
    Style.preview = nil

    themePickerSelfTest()
    themeRepaintSelfTest()
    themeFilesSelfTest()
    print("theme selftest ok")
}

/// The picker's lists, preview, cancel and pick, without a window.
private func themePickerSelfTest() {
    let d = UserDefaults.standard
    d.removeObject(forKey: "themeDark"); d.removeObject(forKey: "themeLight")
    defer { d.removeObject(forKey: "themeDark"); d.removeObject(forKey: "themeLight"); Style.preview = nil }
    let dk = NSAppearance(named: .darkAqua)
    let (dn, ln) = (Themes.names(dark: true), Themes.names(dark: false))
    precondition(dn.count + ln.count == 16 && !dn.isEmpty && !ln.isEmpty, "dark and light lists split all themes")
    precondition(dn.allSatisfy { Themes.named($0, dark: true).name == $0 }, "the dark list holds only dark themes")
    precondition(ln.allSatisfy { Themes.named($0, dark: false).name == $0 }, "the light list holds only light themes")
    precondition(Themes.rows.count == 16 && Themes.rows.allSatisfy { Themes.all[$0.tag].name == $0.title && $0.hint == (Themes.all[$0.tag].dark ? "dark" : "light") }, "picker rows")

    Themes.preview(Themes.dracula, current: Style.pal(dk))
    precondition(Style.pal(dk).name == "Dracula", "preview shows the theme")
    Themes.cancelPreview()
    precondition(Style.pal(dk).name == "Dark Modern" && d.string(forKey: "themeDark") == nil, "cancel goes back, nothing saved")
    Themes.preview(Themes.darkModern, current: Style.pal(dk))
    precondition(Style.preview == nil, "previewing the current theme needs no preview")

    Themes.preview(Themes.solarizedLight, current: Style.pal(dk))
    Themes.pick(Themes.solarizedLight)
    precondition(Themes.light == "Solarized Light" && Themes.dark == "Dark Modern" && Style.preview == nil, "a light theme is saved as the light pick, preview ends")
    Themes.pick(Themes.nord)
    precondition(Themes.dark == "Nord" && Themes.light == "Solarized Light" && Style.pal(dk).name == "Nord", "a dark theme is saved as the dark pick")

    // palette host: every way out ends the preview, and a pick is saved before onClose runs
    let host = PaletteHost(), root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    var events: [String] = [], selected: [Int] = []
    func open(pick: @escaping (Int) -> Void = { _ in }) {
        host.show(in: root, placeholder: "t", items: Themes.rows, onSelect: { selected.append($0) },
                  onClose: { picked in events.append(picked ? "close picked" : "close"); if !picked { Themes.cancelPreview() } }, preselect: 1, onPick: pick)
    }
    open()
    precondition(selected == [1], "preselect reports the row: \(selected)")
    host.panel.select(3)
    precondition(selected == [1, 3], "moving the highlight reports the row: \(selected)")
    Style.preview = Themes.monokai
    host.show(in: root, placeholder: "other", items: [ListRow(title: "x")]) { _ in } // replaces the open palette
    precondition(Style.preview == nil && events == ["close"], "show() over an open preview ends it: \(events)")
    precondition(selected == [1, 3], "the new palette does not report to the old owner")
    Style.preview = Themes.monokai
    open(); host.hide()
    precondition(Style.preview == nil && events == ["close", "close"], "hide() ends the preview: \(events)")
    Style.preview = Themes.monokai
    open { _ in events.append("pick"); Themes.pick(Themes.dracula) }
    host.panel.onPick(0)
    precondition(events.suffix(2) == ["pick", "close picked"] && Themes.dark == "Dracula" && Style.preview == nil, "pick saves, then closes: \(events)")
}

/// A theme switch with no appearance change repaints colors that were written as fixed attributes, and restyles views.
private func themeRepaintSelfTest() {
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    let wasActive = Bench.active
    Bench.active = true // no LSP
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-theme-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; try? FileManager.default.removeItem(at: dir); Themes.dark = Style.oneDark.name }
    var s = "package main\n\nfunc main() {\n}\n"
    for i in 0..<3000 { s += "func f\(i)() { return }\n" }
    let url = dir.appendingPathComponent("t.go")
    try? s.write(to: url, atomically: true, encoding: .utf8)
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    win.appearance = NSAppearance(named: .darkAqua)
    win.contentView = area.view
    let card = CardView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
    area.view.addSubview(card)
    win.contentView?.layoutSubtreeIfNeeded()
    Themes.dark = Style.oneDark.name
    area.open(url)
    let d = area.current!
    let tv = d.textView, lm = tv.layoutManager!
    func color(at i: Int) -> NSColor? { lm.temporaryAttribute(.foregroundColor, atCharacterIndex: i, effectiveRange: nil) as? NSColor }
    func nudge() { d.scroll.reflectScrolledClipView(d.scroll.contentView) }
    let ns = d.ns
    let first = ns.range(of: "func").location, last = ns.range(of: "func", options: .backwards).location
    nudge()
    spin(5) { color(at: first) != nil }
    precondition(color(at: first) == Style.oneDark.color(for: "keyword"), "first paint: One Dark keyword")

    Themes.dark = "Dracula"
    card.needsDisplay = false
    area.themeChanged()
    restyleViews(in: [win])
    let want = Themes.dracula.color(for: "keyword")
    precondition(color(at: first) == want, "keyword at the top follows the new theme")
    tv.scrollRangeToVisible(NSRange(location: ns.length, length: 0))
    nudge()
    spin(5) { color(at: last) == want }
    precondition(color(at: last) == want, "keyword at the end follows the new theme after scrolling")
    var bg: NSColor?
    win.appearance?.performAsCurrentDrawingAppearance { bg = tv.backgroundColor.usingColorSpace(.sRGB) }
    precondition(bg == Themes.dracula.bg, "text view background follows the theme: \(String(describing: bg))")
    precondition(card.window === win, "the styled view is in the window")
    precondition(card.layer?.backgroundColor == Themes.dracula.panel.cgColor, "a styled view's layer follows the theme")
}
