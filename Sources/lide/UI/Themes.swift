import AppKit

/// Built-in color themes. One Dark / One Light are written out in Style.swift; the others come from their published palettes
/// through `theme(...)`, which derives the UI-only colors (panels, borders, muted text) by mixing bg and fg.
/// Themes from files in ~/.config/lide/themes (ThemeFiles.swift) are added after them.
enum Themes {
    static let builtin: [Pal] = [
        Style.oneDark, Style.oneLight, darkModern, lightModern,
        dracula, solarizedDark, solarizedLight, githubDark, githubLight, tokyoNight,
        gruvboxDark, gruvboxLight, catppuccinMocha, catppuccinLatte, nord, monokai,
    ]
    /// From theme files, and why the files that failed were skipped. Set on main by setLoaded.
    private static let lock = NSLock() // Picks.reload may run on the thread that wrote the prefs
    nonisolated(unsafe) private static var _loaded: [Pal] = []
    static var loaded: [Pal] { lock.withLock { _loaded } }
    private(set) static var fileErrors: [String] = []
    static var all: [Pal] { builtin + loaded }

    /// New theme files: a pick whose file is gone falls back to the default (named(...)).
    static func setLoaded(_ themes: [Pal], errors: [String]) {
        lock.withLock { _loaded = themes }
        fileErrors = errors
        Style.picks.reload()
    }

    /// Their published body color is under 4.5:1 on their own background; kept as published.
    static let bodyExempt: Set<String> = ["Solarized Dark", "Solarized Light"]

    /// Used until the user picks a theme, and when a picked one is gone (VS Code's look).
    static var defaultDark: Pal { darkModern }
    static var defaultLight: Pal { lightModern }
    static var dark: String {
        get { UserDefaults.standard.string(forKey: "themeDark") ?? defaultDark.name }
        set { UserDefaults.standard.set(newValue, forKey: "themeDark"); Style.picks.reload() }
    }
    static var light: String {
        get { UserDefaults.standard.string(forKey: "themeLight") ?? defaultLight.name }
        set { UserDefaults.standard.set(newValue, forKey: "themeLight"); Style.picks.reload() }
    }

    static func names(dark: Bool) -> [String] { all.filter { $0.dark == dark }.map(\.name) }

    /// Picker rows: every theme, with its kind as the hint. tag = index in `all`.
    static var rows: [ListRow] { all.enumerated().map { ListRow(title: $1.name, hint: $1.dark ? "dark" : "light", tag: $0) } }

    /// Shows `p` without saving it (nothing to show when it is already the current theme).
    static func preview(_ p: Pal, current: Pal) { Style.preview = p.name == current.name ? nil : p }
    static func cancelPreview() { Style.preview = nil }

    /// Saves the theme in its own slot and ends any preview.
    static func pick(_ p: Pal) {
        if p.dark { dark = p.name } else { light = p.name }
        Style.preview = nil
    }

    /// The theme with this name for the dark or light slot; the default when the name is unknown or belongs to the other slot.
    static func named(_ name: String?, dark: Bool) -> Pal {
        all.first { $0.name == name && $0.dark == dark } ?? (dark ? defaultDark : defaultLight)
    }

    private static func mix(_ a: NSColor, _ b: NSColor, _ t: CGFloat) -> NSColor {
        let (x, y) = (a.usingColorSpace(.sRGB) ?? a, b.usingColorSpace(.sRGB) ?? b)
        return NSColor(srgbRed: x.redComponent + (y.redComponent - x.redComponent) * t, green: x.greenComponent + (y.greenComponent - x.greenComponent) * t,
                       blue: x.blueComponent + (y.blueComponent - x.blueComponent) * t, alpha: 1)
    }
    /// Moves c toward `toward` until it reaches the ratio on every background.
    private static func legible(_ c: NSColor, on bgs: [NSColor], toward: NSColor, _ ratio: Double) -> NSColor {
        var c = c
        for _ in 0..<12 where bgs.contains(where: { Style.contrast(c, $0) < ratio }) { c = mix(c, toward, 0.15) }
        return c
    }

    /// bg, fg, comment and the accents are the theme's published colors; `syntax` overrides the default capture mapping.
    static func theme(_ name: String, dark: Bool, bg: UInt32, fg: UInt32, text: UInt32? = nil, comment: UInt32, accent: UInt32, lift: CGFloat = 1,
                              red: UInt32, orange: UInt32, yellow: UInt32, green: UInt32, cyan: UInt32, blue: UInt32, purple: UInt32,
                              syntax over: [String: UInt32] = [:]) -> Pal {
        let (B, F, T) = (hex(bg), hex(fg), hex(text ?? fg))
        func m(_ t: CGFloat) -> NSColor { mix(B, F, t * lift) } // lift < 1: surfaces stay closer to bg, for a body color with little contrast to spare
        let (panel, bar) = (m(0.04), m(0.09))
        let end: NSColor = dark ? .white : .black // where a derived color goes when it needs more contrast
        var s: [String: UInt32] = [
            "keyword": purple, "string": green, "string.escape": cyan, "string.special": orange, "function": blue, "function.method": blue,
            "type": yellow, "comment": comment, "number": orange, "boolean": orange, "constant": orange, "variable": fg, "variable.parameter": fg,
            "property": red, "operator": cyan, "punctuation": fg, "punctuation.bracket": fg, "tag": red, "attribute": orange, "escape": cyan,
            "constructor": yellow, "label": blue, "module": fg, "namespace": fg,
        ]
        s.merge(over) { _, new in new }
        return Pal(
            name: name, dark: dark, bg: B, panel: panel, bar: bar, border: m(0.18), borderVariant: m(0.10), focus: hex(accent),
            text: T, fg: F, muted: legible(mix(F, B, 0.25), on: [B, panel, bar], toward: end, 4.5), placeholder: legible(mix(F, B, 0.4), on: [B], toward: end, 4.5),
            accent: legible(hex(accent), on: [B, panel], toward: end, 4.5),
            selection: hex(accent, 0x3d / 255), currentLine: panel.withAlphaComponent(0xbf / 255), lineNo: mix(F, B, 0.55), lineNoActive: F,
            selectedRow: m(0.14), hover: m(0.07), searchMatch: hex(accent, (dark ? 0x66 : 0x4d) / 255),
            error: legible(hex(red), on: [bar], toward: end, 3), warn: legible(hex(yellow), on: [bar], toward: end, 3), info: hex(blue), hint: hex(comment),
            gitAdd: hex(green), gitMod: hex(yellow), gitDel: hex(red),
            syntax: s.mapValues { hex($0) })
    }

// VS Code's "Dark Modern" / "Light Modern" (MIT, microsoft/vscode extensions/theme-defaults): workbench and Dark+/Light+ token colors.
    static let darkModern = Pal(
        name: "Dark Modern", dark: true, bg: hex(0x1f1f1f), panel: hex(0x181818), bar: hex(0x181818), border: hex(0x2b2b2b),
        borderVariant: hex(0x2b2b2b), focus: hex(0x0078d4),
        text: hex(0xcccccc), fg: hex(0xcccccc), muted: hex(0x9d9d9d), placeholder: hex(0x989898), accent: hex(0x4daafc),
        selection: hex(0x264f78), currentLine: hex(0x282828), lineNo: hex(0x6e7681), lineNoActive: hex(0xcccccc),
        selectedRow: hex(0x04395e), hover: hex(0x2a2d2e), searchMatch: hex(0x9e6a03, 0x80 / 255),
        error: hex(0xf85149), warn: hex(0xcca700), info: hex(0x3794ff), hint: hex(0x8b949e),
        gitAdd: hex(0x81b88b), gitMod: hex(0xe2c08d), gitDel: hex(0xc74e39),
        syntax: [
            "keyword": hex(0x569cd6), "string": hex(0xce9178), "string.escape": hex(0xd7ba7d), "string.special": hex(0xd16969),
            "function": hex(0xdcdcaa), "function.method": hex(0xdcdcaa), "type": hex(0x4ec9b0), "comment": hex(0x6a9955),
            "number": hex(0xb5cea8), "boolean": hex(0x569cd6), "constant": hex(0x4fc1ff), "variable": hex(0x9cdcfe),
            "variable.parameter": hex(0x9cdcfe), "property": hex(0x9cdcfe), "operator": hex(0xd4d4d4),
            "punctuation": hex(0xcccccc), "punctuation.bracket": hex(0xcccccc), "tag": hex(0x569cd6), "attribute": hex(0x9cdcfe),
            "escape": hex(0xd7ba7d), "constructor": hex(0x4ec9b0), "label": hex(0xc8c8c8), "module": hex(0x4ec9b0), "namespace": hex(0x4ec9b0),
        ])
    static let lightModern = Pal(
        name: "Light Modern", dark: false, bg: hex(0xffffff), panel: hex(0xf8f8f8), bar: hex(0xf8f8f8), border: hex(0xe5e5e5),
        borderVariant: hex(0xe5e5e5), focus: hex(0x005fb8),
        text: hex(0x3b3b3b), fg: hex(0x3b3b3b), muted: hex(0x616161), placeholder: hex(0x767676), accent: hex(0x005fb8), // muted: Light Modern's descriptionForeground equals its text; a gray keeps notes apart
        selection: hex(0xadd6ff), currentLine: hex(0xeeeeee), lineNo: hex(0x6e7681), lineNoActive: hex(0x171184),
        selectedRow: hex(0xe8e8e8), hover: hex(0xf2f2f2), searchMatch: hex(0xa8ac94, 0x80 / 255),
        error: hex(0xc72e0f), warn: hex(0x8a6400), info: hex(0x005fb8), hint: hex(0x616161),
        gitAdd: hex(0x2d883e), gitMod: hex(0x895503), gitDel: hex(0xad0707),
        syntax: [
            "keyword": hex(0x0000ff), "string": hex(0xa31515), "string.escape": hex(0xee0000), "string.special": hex(0x811f3f),
            "function": hex(0x795e26), "function.method": hex(0x795e26), "type": hex(0x267f99), "comment": hex(0x008000),
            "number": hex(0x098658), "boolean": hex(0x0000ff), "constant": hex(0x0070c1), "variable": hex(0x001080),
            "variable.parameter": hex(0x001080), "property": hex(0x001080), "operator": hex(0x000000),
            "punctuation": hex(0x3b3b3b), "punctuation.bracket": hex(0x3b3b3b), "tag": hex(0x800000), "attribute": hex(0xe50000),
            "escape": hex(0xee0000), "constructor": hex(0x267f99), "label": hex(0x000000), "module": hex(0x267f99), "namespace": hex(0x267f99),
        ])
    static let dracula = theme("Dracula", dark: true, bg: 0x282a36, fg: 0xf8f8f2, comment: 0x6272a4, accent: 0xbd93f9,
        red: 0xff5555, orange: 0xffb86c, yellow: 0xf1fa8c, green: 0x50fa7b, cyan: 0x8be9fd, blue: 0x8be9fd, purple: 0xbd93f9,
        syntax: ["keyword": 0xff79c6, "string": 0xf1fa8c, "function": 0x50fa7b, "function.method": 0x50fa7b, "type": 0x8be9fd, "number": 0xbd93f9,
                 "boolean": 0xbd93f9, "constant": 0xbd93f9, "variable.parameter": 0xffb86c, "property": 0xf8f8f2, "operator": 0xff79c6,
                 "tag": 0xff79c6, "attribute": 0x50fa7b, "escape": 0xff79c6, "string.escape": 0xff79c6, "constructor": 0x8be9fd, "label": 0x8be9fd])

    static let solarizedDark = theme("Solarized Dark", dark: true, bg: 0x002b36, fg: 0x839496, text: 0x93a1a1, comment: 0x586e75, accent: 0x268bd2,
        red: 0xdc322f, orange: 0xcb4b16, yellow: 0xb58900, green: 0x859900, cyan: 0x2aa198, blue: 0x268bd2, purple: 0x6c71c4,
        syntax: solarizedSyntax)
    static let solarizedLight = theme("Solarized Light", dark: false, bg: 0xfdf6e3, fg: 0x657b83, text: 0x586e75, comment: 0x93a1a1, accent: 0x268bd2, lift: 0.5,
        red: 0xdc322f, orange: 0xcb4b16, yellow: 0xb58900, green: 0x859900, cyan: 0x2aa198, blue: 0x268bd2, purple: 0x6c71c4,
        syntax: solarizedSyntax)
    private static let solarizedSyntax: [String: UInt32] = [
        "keyword": 0x859900, "string": 0x2aa198, "number": 0x2aa198, "boolean": 0x2aa198, "constant": 0x2aa198, "function": 0x268bd2,
        "function.method": 0x268bd2, "type": 0xb58900, "property": 0x268bd2, "operator": 0x859900, "tag": 0x268bd2, "attribute": 0xb58900,
        "escape": 0xcb4b16, "string.escape": 0xcb4b16, "string.special": 0xcb4b16, "constructor": 0xb58900, "label": 0x268bd2,
    ]

    static let githubDark = theme("GitHub Dark", dark: true, bg: 0x0d1117, fg: 0xe6edf3, comment: 0x8b949e, accent: 0x2f81f7,
        red: 0xf85149, orange: 0xffa657, yellow: 0xd29922, green: 0x3fb950, cyan: 0x79c0ff, blue: 0x79c0ff, purple: 0xd2a8ff,
        syntax: ["keyword": 0xff7b72, "string": 0xa5d6ff, "string.escape": 0x79c0ff, "string.special": 0xa5d6ff, "function": 0xd2a8ff, "function.method": 0xd2a8ff,
                 "type": 0xffa657, "number": 0x79c0ff, "boolean": 0x79c0ff, "constant": 0x79c0ff, "property": 0x79c0ff, "operator": 0xff7b72,
                 "tag": 0x7ee787, "attribute": 0x79c0ff, "escape": 0x79c0ff, "constructor": 0xffa657, "label": 0x79c0ff])
    static let githubLight = theme("GitHub Light", dark: false, bg: 0xffffff, fg: 0x1f2328, comment: 0x59636e, accent: 0x0969da,
        red: 0xcf222e, orange: 0x953800, yellow: 0x9a6700, green: 0x1a7f37, cyan: 0x0550ae, blue: 0x0550ae, purple: 0x8250df,
        syntax: ["keyword": 0xcf222e, "string": 0x0a3069, "string.escape": 0x0550ae, "string.special": 0x0a3069, "function": 0x8250df, "function.method": 0x8250df,
                 "type": 0x953800, "number": 0x0550ae, "boolean": 0x0550ae, "constant": 0x0550ae, "property": 0x0550ae, "operator": 0xcf222e,
                 "tag": 0x116329, "attribute": 0x0550ae, "escape": 0x0550ae, "constructor": 0x953800, "label": 0x0550ae])

    static let tokyoNight = theme("Tokyo Night", dark: true, bg: 0x1a1b26, fg: 0xc0caf5, comment: 0x565f89, accent: 0x7aa2f7,
        red: 0xf7768e, orange: 0xff9e64, yellow: 0xe0af68, green: 0x9ece6a, cyan: 0x7dcfff, blue: 0x7aa2f7, purple: 0xbb9af7,
        syntax: ["type": 0x2ac3de, "property": 0x73daca, "operator": 0x89ddff, "string.escape": 0x89ddff, "escape": 0x89ddff, "variable.parameter": 0xe0af68,
                 "attribute": 0xbb9af7, "constructor": 0x2ac3de, "punctuation": 0x9aa5ce, "punctuation.bracket": 0x9aa5ce])

    static let gruvboxDark = theme("Gruvbox Dark", dark: true, bg: 0x282828, fg: 0xebdbb2, comment: 0x928374, accent: 0x83a598,
        red: 0xfb4934, orange: 0xfe8019, yellow: 0xfabd2f, green: 0xb8bb26, cyan: 0x8ec07c, blue: 0x83a598, purple: 0xd3869b,
        syntax: ["keyword": 0xfb4934, "function": 0xb8bb26, "function.method": 0xb8bb26, "number": 0xd3869b, "boolean": 0xd3869b, "constant": 0xd3869b,
                 "property": 0x83a598, "operator": 0x8ec07c, "tag": 0x8ec07c, "attribute": 0xfabd2f, "string.escape": 0xfe8019, "escape": 0xfe8019])
    static let gruvboxLight = theme("Gruvbox Light", dark: false, bg: 0xfbf1c7, fg: 0x3c3836, comment: 0x928374, accent: 0x076678,
        red: 0x9d0006, orange: 0xaf3a03, yellow: 0xb57614, green: 0x79740e, cyan: 0x427b58, blue: 0x076678, purple: 0x8f3f71,
        syntax: ["keyword": 0x9d0006, "function": 0x79740e, "function.method": 0x79740e, "number": 0x8f3f71, "boolean": 0x8f3f71, "constant": 0x8f3f71,
                 "property": 0x076678, "operator": 0x427b58, "tag": 0x427b58, "attribute": 0xb57614, "string.escape": 0xaf3a03, "escape": 0xaf3a03])

    static let catppuccinMocha = theme("Catppuccin Mocha", dark: true, bg: 0x1e1e2e, fg: 0xcdd6f4, comment: 0x6c7086, accent: 0xb4befe,
        red: 0xf38ba8, orange: 0xfab387, yellow: 0xf9e2af, green: 0xa6e3a1, cyan: 0x89dceb, blue: 0x89b4fa, purple: 0xcba6f7,
        syntax: ["property": 0xb4befe, "operator": 0x89dceb, "tag": 0x89b4fa, "attribute": 0xf9e2af, "variable.parameter": 0xeba0ac,
                 "string.escape": 0xf5c2e7, "escape": 0xf5c2e7, "punctuation": 0x9399b2, "punctuation.bracket": 0x9399b2])
    static let catppuccinLatte = theme("Catppuccin Latte", dark: false, bg: 0xeff1f5, fg: 0x4c4f69, comment: 0x9ca0b0, accent: 0x7287fd,
        red: 0xd20f39, orange: 0xfe640b, yellow: 0xdf8e1d, green: 0x40a02b, cyan: 0x04a5e5, blue: 0x1e66f5, purple: 0x8839ef,
        syntax: ["property": 0x7287fd, "operator": 0x04a5e5, "tag": 0x1e66f5, "attribute": 0xdf8e1d, "variable.parameter": 0xe64553,
                 "string.escape": 0xea76cb, "escape": 0xea76cb, "punctuation": 0x7c7f93, "punctuation.bracket": 0x7c7f93])

    static let nord = theme("Nord", dark: true, bg: 0x2e3440, fg: 0xd8dee9, comment: 0x616e88, accent: 0x88c0d0,
        red: 0xbf616a, orange: 0xd08770, yellow: 0xebcb8b, green: 0xa3be8c, cyan: 0x8fbcbb, blue: 0x81a1c1, purple: 0xb48ead,
        syntax: ["keyword": 0x81a1c1, "function": 0x88c0d0, "function.method": 0x88c0d0, "type": 0x8fbcbb, "number": 0xb48ead, "boolean": 0x81a1c1,
                 "constant": 0xd8dee9, "property": 0xd8dee9, "operator": 0x81a1c1, "tag": 0x81a1c1, "attribute": 0x8fbcbb, "string.escape": 0xebcb8b,
                 "escape": 0xebcb8b, "constructor": 0x8fbcbb, "label": 0x88c0d0])

    static let monokai = theme("Monokai", dark: true, bg: 0x272822, fg: 0xf8f8f2, comment: 0x75715e, accent: 0x66d9ef,
        red: 0xf92672, orange: 0xfd971f, yellow: 0xe6db74, green: 0xa6e22e, cyan: 0x66d9ef, blue: 0x66d9ef, purple: 0xae81ff,
        syntax: ["keyword": 0xf92672, "string": 0xe6db74, "function": 0xa6e22e, "function.method": 0xa6e22e, "type": 0x66d9ef, "number": 0xae81ff,
                 "boolean": 0xae81ff, "constant": 0xae81ff, "variable.parameter": 0xfd971f, "property": 0xf8f8f2, "operator": 0xf92672, "tag": 0xf92672,
                 "attribute": 0xa6e22e, "escape": 0xae81ff, "string.escape": 0xae81ff, "constructor": 0xa6e22e, "label": 0x66d9ef])
}

/// Pal fields as one line of RRGGBBAA hex, so a theme can be compared with a recorded copy.
func palFingerprint(_ p: Pal) -> String {
    func h(_ c: NSColor) -> String {
        let s = c.usingColorSpace(.sRGB) ?? c
        return [s.redComponent, s.greenComponent, s.blueComponent, s.alphaComponent].map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
    }
    let f: [(String, NSColor)] = [
        ("bg", p.bg), ("panel", p.panel), ("bar", p.bar), ("border", p.border), ("borderVariant", p.borderVariant), ("focus", p.focus),
        ("text", p.text), ("fg", p.fg), ("muted", p.muted), ("placeholder", p.placeholder), ("accent", p.accent),
        ("selection", p.selection), ("currentLine", p.currentLine), ("lineNo", p.lineNo), ("lineNoActive", p.lineNoActive),
        ("selectedRow", p.selectedRow), ("hover", p.hover), ("searchMatch", p.searchMatch),
        ("error", p.error), ("warn", p.warn), ("info", p.info), ("hint", p.hint), ("gitAdd", p.gitAdd), ("gitMod", p.gitMod), ("gitDel", p.gitDel),
    ]
    return "dark=\(p.dark ? 1 : 0) " + (f.map { "\($0.0)=\(h($0.1))" } + p.syntax.keys.sorted().map { "\($0)=\(h(p.syntax[$0]!))" }).joined(separator: " ")
}

/// After a palette change: every custom view of these windows (and their child windows, like the search panel) redraws with the new colors.
func restyleViews(in windows: [NSWindow]) {
    func walk(_ v: NSView) { (v as? StyledView)?.restyle(); v.needsDisplay = true; v.subviews.forEach(walk) }
    for w in windows + windows.flatMap({ $0.childWindows ?? [] }) {
        if w is SearchWindow { w.backgroundColor = Style.dyn { $0.panel } }
        (w.contentView?.superview ?? w.contentView).map(walk)
    }
}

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
