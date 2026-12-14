import AppKit

// MARK: - Self test (temp folders only: never the user's ~/.config/lide/themes)

private let zedFixture = #"""
{
  "$schema": "https://zed.dev/schema/themes/v0.2.0.json",
  // comments and trailing commas are fine
  "name": "Test",
  "themes": [
    {
      "name": "Zed Test Dark",
      "appearance": "dark",
      "style": {
        "background": "#3b414dff",
        "text": "#dce0e5ff",
        "text.accent": "#74ade8ff",
        "editor.foreground": "#acb2beff",
        "editor.background": "#282c33ff",
        "terminal.ansi.red": "#e06c75ff",
        "error": "#d07277ff",
        "panel.focused_border": null,
        "players": [{ "cursor": "#74ade8ff", "selection": "#74ade83d" }],
        "syntax": {
          "comment": { "color": "#5d636fff", "font_style": null, "font_weight": null },
          "keyword": { "color": "#b477cfff", "font_style": null, "font_weight": null },
          "string": { "color": "#a1c181ff", "font_style": null, "font_weight": null },
        },
      },
    },
    { "name": "Zed Test Light", "appearance": "light", "style": { "editor.background": "#fdfdfdff" } },
  ]
}
"""#

// tinted-theming/schemes base16/gruvbox-dark-hard.yaml
private let base16Fixture = #"""
system: "base16"
name: "Gruvbox dark, hard"
author: "Dawid Kurek (dawikur@gmail.com), morhetz (https://github.com/morhetz/gruvbox)"
variant: "dark"
palette:
  base00: "#1d2021" # ----
  base01: "#3c3836" # ---
  base02: "#504945" # --
  base03: "#665c54" # -
  base04: "#bdae93" # +
  base05: "#d5c4a1" # ++
  base06: "#ebdbb2" # +++
  base07: "#fbf1c7" # ++++
  base08: "#fb4934" # red
  base09: "#fe8019" # orange
  base0A: "#fabd2f" # yellow
  base0B: "#b8bb26" # green
  base0C: "#8ec07c" # aqua/cyan
  base0D: "#83a598" # blue
  base0E: "#d3869b" # purple
  base0F: "#d65d0e" # brown
"""#

// the older flat form, no "#", no variant
private let base16FlatFixture = #"""
scheme: "Flat Light"
author: Someone's name
base00: "fafafa"
base03: a0a1a7
base05: 383a42 # body
base0B: '50a14f'
base0E: "a626a4"
"""#

// trimmed from helix runtime/themes/onedark.toml
private let helixFixture = #"""
# Author : Gokul Soumya

"tag" = { fg = "red" }
"comment" = { fg = "light-gray", modifiers = ["italic"] } # a comment
"constant.numeric" = { fg = "gold" }
"keyword" = { fg = "red" }
"keyword.control" = { fg = "purple" }
"string" = "green"
"variable.other.member" = { fg = "red" }
"diff.plus" = "green"
"diagnostic.error".underline = { color = "red", style = "curl" }
"error" = { fg = "red", modifiers = ["bold"] }
"ui.background" = { bg = "black" }
"ui.highlight.frameline" = { bg = "#97202a" }
"ui.text" = { fg = "white" }
"ui.bufferline.active" = { fg = "light-black", bg = "blue", underline = { color = "light-black", style = "line" } }
"ui.virtual.whitespace" = [
  "x", # a list over lines
]

["ui.linenr"]
fg = "linenr"

[palette]

red = "#E06C75"
green = "#98C379"
gold = "#D19A66"
purple = "#C678DD"
white = "#ABB2BF"
black = "#282C34"
light-black = "#2C323C"
light-gray = "#5C6370" # comments
linenr = "#4B5263"
"""#

func themeFilesSelfTest() {
    let dk = NSAppearance(named: .darkAqua)
    func hx(_ c: NSColor?) -> String {
        guard let c, let s = c.usingColorSpace(.sRGB) else { return "nil" }
        return [s.redComponent, s.greenComponent, s.blueComponent].map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
    }
    func check(_ p: Pal, _ want: [String: String], _ what: String) {
        let got: [String: String] = ["bg": hx(p.bg), "text": hx(p.fg), "keyword": hx(p.syntax["keyword"]), "string": hx(p.syntax["string"]), "comment": hx(p.syntax["comment"])]
        for (k, v) in want { precondition(got[k] == v, "\(what) \(k): \(got[k] ?? "nil") != \(v)") }
        precondition(Set(p.syntax.keys) == Set(Style.oneDark.syntax.keys), "\(what): every capture has a color")
    }
    func parse(_ s: String, _ ext: String, _ stem: String = "t") throws -> [Pal] { try Themes.parseFile(Data(s.utf8), ext: ext, stem: stem) }

    // each format: named colors
    guard let zed = try? parse(zedFixture, "json") else { preconditionFailure("zed fixture parses") }
    precondition(zed.map(\.name) == ["Zed Test Dark", "Zed Test Light"] && zed[0].dark && !zed[1].dark, "zed names and appearance")
    check(zed[0], ["bg": "282c33", "text": "acb2be", "keyword": "b477cf", "string": "a1c181", "comment": "5d636f"], "zed")
    precondition(hx(zed[0].text) == "dce0e5", "zed text")
    check(zed[1], ["bg": "fdfdfd", "text": hx(Style.oneLight.fg)], "zed partial: One Light for the rest")
    guard let b16 = try? parse(base16Fixture, "yaml").first else { preconditionFailure("base16 fixture parses") }
    precondition(b16.name == "Gruvbox dark, hard" && b16.dark, "base16 name and variant")
    check(b16, ["bg": "1d2021", "text": "d5c4a1", "keyword": "d3869b", "string": "b8bb26", "comment": "665c54"], "base16")
    guard let flat = try? parse(base16FlatFixture, "yml").first else { preconditionFailure("flat base16 parses") }
    precondition(flat.name == "Flat Light" && !flat.dark, "flat base16: light from the background")
    check(flat, ["bg": "fafafa", "text": "383a42", "keyword": "a626a4", "string": "50a14f", "comment": "a0a1a7"], "flat base16")
    guard let hel = try? parse(helixFixture, "toml", "onedark").first else { preconditionFailure("helix fixture parses") }
    precondition(hel.name == "onedark" && hel.dark, "helix name from the file, dark from the background")
    check(hel, ["bg": "282c34", "text": "abb2bf", "keyword": "e06c75", "string": "98c379", "comment": "5c6370"], "helix")
    precondition(hx(hel.syntax["property"]) == "e06c75" && hx(hel.syntax["number"]) == "d19a66", "helix scopes map to captures")
    guard let inh = try? parse("inherits = \"dracula\"\n\"keyword\" = \"#123456\"\n", "toml", "mine").first else { preconditionFailure("inherits parses") }
    precondition(inh.dark && hx(inh.bg) == "282a36" && hx(inh.syntax["keyword"]) == "123456" && hx(inh.syntax["string"]) == hx(Themes.dracula.syntax["string"]),
                 "helix inherits a built-in: \(hx(inh.bg))")
    let other = try? parse("inherits = \"no-such\"\n\"ui.background\" = { bg = \"#ffffff\" }\n", "toml")
    precondition(other?.first?.dark == false, "unknown inherits is ignored")

    // broken input: an error, never a crash
    let broken: [(String, String)] = [
        ("{ not json", "json"), ("{\"themes\": []}", "json"), ("{\"themes\": [{\"name\": \"x\"}]}", "json"), ("[1, 2]", "json"),
        ("\"keyword\" = { fg = \"red\"", "toml"), ("x = \"open", "toml"), ("just words", "toml"), ("[palette]\nred = nope", "toml"), ("# only a comment", "toml"),
        ("{ not yaml", "yaml"), ("name: x", "yaml"), ("base00: \"#000", "yaml"),
    ]
    for (s, ext) in broken {
        do { _ = try parse(s, ext); preconditionFailure("broken \(ext) is an error: \(s)") } catch let e as ThemeFileError { precondition(!e.reason.isEmpty, "a reason") } catch { preconditionFailure("\(error)") }
    }
    precondition((try? Themes.parseFile(Data([0xff, 0xfe, 0x00]), ext: "toml", stem: "x")) == nil, "not UTF-8")
    for (s, ext) in [(base16Fixture, "yaml"), (helixFixture, "toml")] {
        precondition((try? parse(s.replacingOccurrences(of: "\n", with: "\r\n"), ext))?.first != nil, "\(ext) with CRLF line ends")
    }
    let longName = "e" + String(repeating: "\u{301}", count: 5000) + "\\nx" // JSON escape: a newline in the name
    let named = try? parse("{\"themes\": [{\"name\": \"\(longName)\", \"appearance\": \"dark\"}]}", "json")
    precondition(named?.first.map { $0.name.unicodeScalars.count <= 80 && !$0.name.contains("\n") } == true, "names are capped and one line")
    // every cut of each fixture: a theme or an error, nothing else (debug builds trap on bad indexes)
    for (s, ext) in [(zedFixture, "json"), (base16Fixture, "yaml"), (base16FlatFixture, "yaml"), (helixFixture, "toml")] {
        let cs = Array(s)
        for n in 0...cs.count { _ = try? parse(String(cs[..<n]), ext) }
    }

    // the folder: sorted, bad files skipped with the file name, built-in names kept
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("lide-themefiles-\(getpid())")
    let dir = tmp.appendingPathComponent("config/themes")
    defer { Themes.setLoaded([], errors: []); try? fm.removeItem(at: tmp) }
    try? fm.createDirectory(at: tmp.appendingPathComponent("config"), withIntermediateDirectories: true)
    var changes = 0
    let folder = ThemeFolder(dir) { changes += 1 } // the folder does not exist yet
    defer { folder.stop() }
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let files: [String: String] = ["a.json": zedFixture, "b.yaml": base16Fixture, "c.toml": helixFixture, "bad.json": "{ not json",
                                   "dup.yaml": base16Fixture.replacingOccurrences(of: "Gruvbox dark, hard", with: "Dracula"), "notes.txt": "x"]
    for (f, s) in files { try? s.write(to: dir.appendingPathComponent(f), atomically: true, encoding: .utf8) }
    try? Data(count: Themes.maxFileBytes + 1).write(to: dir.appendingPathComponent("big.toml"))
    let r = Themes.loadFiles(dir)
    precondition(r.themes.map(\.name) == ["Zed Test Dark", "Zed Test Light", "Gruvbox dark, hard", "c"], "loaded: \(r.themes.map(\.name))")
    precondition(r.errors.count == 3 && ["bad.json", "big.toml", "dup.yaml"].allSatisfy { f in r.errors.contains { $0.hasPrefix(f + ":") } }, "errors: \(r.errors)")
    precondition(Themes.loadFiles(tmp.appendingPathComponent("none")).themes.isEmpty, "no folder: nothing")

    // picks: a loaded theme can be picked; when its file goes, the default comes back
    Themes.setLoaded(r.themes, errors: r.errors)
    precondition(Themes.all.count == 20 && Themes.names(dark: true).contains("Zed Test Dark"), "loaded themes are listed")
    Themes.dark = "Zed Test Dark"
    precondition(Style.pal(dk).name == "Zed Test Dark" && hx(Style.pal(dk).bg) == "282c33", "a loaded theme is picked")
    Themes.setLoaded([], errors: [])
    precondition(Style.pal(dk).name == "Dark Modern" && Themes.dark == "Zed Test Dark", "file gone: default, pick kept for when it comes back")
    UserDefaults.standard.removeObject(forKey: "themeDark")

    // the app: reloading the folder lists a new file, a deleted picked file goes back to the default, a bad file is reported
    let app = AppDelegate()
    app.headless = true
    app.buildWindow()
    precondition(Themes.loaded.isEmpty, "headless: the user's theme files are not read")
    let appDir = tmp.appendingPathComponent("app")
    try? fm.createDirectory(at: appDir, withIntermediateDirectories: true)
    try? zedFixture.write(to: appDir.appendingPathComponent("z.json"), atomically: true, encoding: .utf8)
    app.reloadThemeFiles(appDir)
    precondition(Themes.names(dark: true).contains("Zed Test Dark") && Themes.fileErrors.isEmpty, "a new file is listed")
    Themes.dark = "Zed Test Dark"
    app.themeChanged()
    precondition(Style.pal(dk).name == "Zed Test Dark", "picked")
    try? fm.removeItem(at: appDir.appendingPathComponent("z.json"))
    try? "{ not json".write(to: appDir.appendingPathComponent("bad.json"), atomically: true, encoding: .utf8)
    app.reloadThemeFiles(appDir)
    precondition(Style.pal(dk).name == "Dark Modern" && !Themes.names(dark: true).contains("Zed Test Dark"), "deleted file: default again")
    precondition(Themes.fileErrors.count == 1 && Themes.fileErrors[0].hasPrefix("bad.json:"), "a bad file is reported: \(Themes.fileErrors)")
    UserDefaults.standard.removeObject(forKey: "themeDark")

    // the watcher saw the folder appear and fill
    let end = Date(timeIntervalSinceNow: 5)
    while changes == 0 && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
    precondition(changes > 0, "a new themes folder is seen")
}
