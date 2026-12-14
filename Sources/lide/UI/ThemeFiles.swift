import AppKit

// Theme files in ~/.config/lide/themes: Zed .json, Base16/Base24 .yaml/.yml, Helix .toml.
// Only colors are read: small hand-written readers (no deps), size-capped, nothing in a file can run or load anything.

struct ThemeFileError: Error { let reason: String }
private func fail(_ r: String) -> ThemeFileError { ThemeFileError(reason: r) }

/// The colors a file gives. nil: taken from the fallback theme.
struct ThemeSlots {
    var bg, fg, text, comment, accent, red, orange, yellow, green, cyan, blue, purple: UInt32?
    var syntax: [String: UInt32] = [:]
    var isEmpty: Bool { [bg, fg, text, comment, accent, red, orange, yellow, green, cyan, blue, purple].allSatisfy { $0 == nil } && syntax.isEmpty }
}

extension Themes {
    static let fileDir = UserServers.url.deletingLastPathComponent().appendingPathComponent("themes")
    static let maxFileBytes = 1 << 20, maxFiles = 100

    /// Every theme in the folder, sorted by file name, and one error line ("file: reason") per file or theme skipped.
    static func loadFiles(_ dir: URL) -> (themes: [Pal], errors: [String]) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return ([], []) }
        let files = names.filter { ["json", "yaml", "yml", "toml"].contains(($0 as NSString).pathExtension.lowercased()) }.sorted()
        var themes: [Pal] = [], errors: [String] = [], used = Set(builtin.map(\.name))
        if files.count > maxFiles { errors.append("only the first \(maxFiles) of \(files.count) theme files are read") }
        for f in files.prefix(maxFiles) {
            let url = dir.appendingPathComponent(f)
            do {
                // O_NONBLOCK: a FIFO put here can't hang the open; fstat checks the file that was really opened
                let fd = open(url.path, O_RDONLY | O_NONBLOCK)
                guard fd >= 0 else { throw fail(String(cString: strerror(errno))) }
                let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                var st = stat()
                guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { throw fail("not a regular file") }
                guard st.st_size <= maxFileBytes else { throw fail("larger than 1 MB") }
                let data = try h.read(upToCount: maxFileBytes + 1) ?? Data()
                guard data.count <= maxFileBytes else { throw fail("larger than 1 MB") }
                for p in try parseFile(data, ext: (f as NSString).pathExtension.lowercased(), stem: (f as NSString).deletingPathExtension) {
                    if used.insert(p.name).inserted { themes.append(p) } else { errors.append("\(f): the name \"\(p.name)\" is already used") }
                }
            } catch let e as ThemeFileError {
                errors.append("\(f): \(e.reason)")
            } catch {
                errors.append("\(f): \(error.localizedDescription)")
            }
        }
        return (themes, errors)
    }

    static func parseFile(_ data: Data, ext: String, stem: String) throws -> [Pal] {
        if ext == "json" { return try parseZed(data) }
        guard let text = String(data: data, encoding: .utf8) else { throw fail("not UTF-8 text") }
        return ext == "toml" ? [try parseHelix(text, name: stem)] : [try parseBase16(text, name: stem)]
    }

    /// A theme from a file. Missing colors come from `inherit` (Helix) or One Dark / One Light.
    static func fromFile(_ name: String, dark: Bool, _ s: ThemeSlots, inherit: Pal? = nil) -> Pal {
        let f = inherit ?? (dark ? Style.oneDark : Style.oneLight)
        func u(_ c: NSColor) -> UInt32 {
            let c = c.usingColorSpace(.sRGB) ?? c
            return [c.redComponent, c.greenComponent, c.blueComponent].reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) }
        }
        let fg = s.fg ?? s.text ?? u(f.fg)
        var syntax = inherit.map { $0.syntax.mapValues(u) } ?? [:]
        syntax.merge(s.syntax) { _, new in new }
        return theme(name, dark: dark, bg: s.bg ?? u(f.bg), fg: fg, text: s.text ?? (s.fg == nil ? u(f.text) : fg),
                     comment: s.comment ?? u(f.color(for: "comment")), accent: s.accent ?? s.blue ?? u(f.accent),
                     red: s.red ?? u(f.error), orange: s.orange ?? u(f.color(for: "number")), yellow: s.yellow ?? u(f.warn),
                     green: s.green ?? u(f.gitAdd), cyan: s.cyan ?? u(f.color(for: "operator")), blue: s.blue ?? u(f.color(for: "function")),
                     purple: s.purple ?? u(f.color(for: "keyword")), syntax: syntax)
    }

    /// "#rgb", "#rrggbb" or "#rrggbbaa" (alpha dropped); the # is optional.
    static func hexColor(_ s: String) -> UInt32? {
        var h = Substring(s.trimmingCharacters(in: .whitespaces))
        if h.hasPrefix("#") { h = h.dropFirst() }
        guard [3, 6, 8].contains(h.count), h.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        if h.count == 3 { h = Substring(h.map { "\($0)\($0)" }.joined()) }
        return UInt32(h.prefix(6), radix: 16)
    }

    private static func name(_ s: String?) -> String? {
        let scalars = (s ?? "").unicodeScalars.prefix(80).map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0 }
        let n = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? nil : n
    }

    // MARK: Zed

    /// Zed theme family: {"themes": [{"name", "appearance": "dark"|"light", "style": {...}}]}. Comments and trailing commas are allowed.
    static func parseZed(_ data: Data) throws -> [Pal] {
        let obj: Any
        do { obj = try JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) } catch { throw fail("not valid JSON") }
        guard let list = (obj as? [String: Any])?["themes"] as? [[String: Any]], !list.isEmpty else { throw fail("no \"themes\" list") }
        return try list.prefix(64).map { t in
            guard let name = name(t["name"] as? String) else { throw fail("a theme has no name") }
            guard let look = t["appearance"] as? String, look == "dark" || look == "light" else { throw fail("\(name): appearance must be \"dark\" or \"light\"") }
            let style = t["style"] as? [String: Any] ?? [:], syntax = style["syntax"] as? [String: Any] ?? [:]
            func c(_ k: String) -> UInt32? { (style[k] as? String).flatMap(hexColor) }
            func sc(_ k: String) -> UInt32? { ((syntax[k] as? [String: Any])?["color"] as? String).flatMap(hexColor) }
            var s = ThemeSlots()
            s.bg = c("editor.background") ?? c("background")
            s.fg = c("editor.foreground") ?? c("text")
            s.text = c("text")
            s.comment = sc("comment")
            s.accent = c("text.accent")
            s.red = c("error") ?? c("terminal.ansi.red")
            s.yellow = c("warning") ?? c("terminal.ansi.yellow")
            s.green = c("created") ?? c("terminal.ansi.green")
            s.cyan = c("terminal.ansi.cyan")
            s.blue = sc("function") ?? c("terminal.ansi.blue")
            s.purple = sc("keyword") ?? c("terminal.ansi.magenta")
            s.orange = sc("number")
            for k in Style.oneDark.syntax.keys { if let v = sc(k) { s.syntax[k] = v } } // lide uses Zed's capture names
            return fromFile(name, dark: look == "dark", s)
        }
    }

    // MARK: Base16 / Base24 YAML

    /// tinted-theming scheme: `palette:` with base00..base0F, or the older flat `base00: "..."` keys. Only `key: value` lines are read.
    static func parseBase16(_ text: String, name stem: String) throws -> Pal {
        var kv: [String: String] = [:]
        for (i, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line == "---" || line == "..." { continue }
            guard let colon = line.firstIndex(of: ":") else {
                if raw.first == " " || raw.first == "\t" { continue } // the rest of a long text value
                throw fail("line \(i + 1): expected \"key: value\"")
            }
            let key = line[..<colon].trimmingCharacters(in: CharacterSet(charactersIn: " \"'")).lowercased()
            var v = Substring(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            if let q = v.first, q == "\"" || q == "'" {
                guard let end = v.dropFirst().firstIndex(of: q) else { throw fail("line \(i + 1): a quote is not closed") }
                v = v[v.index(after: v.startIndex)..<end]
            } else if let hash = v.range(of: " #") {
                v = v[..<hash.lowerBound]
            }
            kv[key] = String(v).trimmingCharacters(in: .whitespaces)
        }
        func c(_ k: String) -> UInt32? { kv[k].flatMap(hexColor) }
        guard let bg = c("base00"), let fg = c("base05") else { throw fail("not a Base16 scheme: base00 and base05 are needed") }
        let dark: Bool
        switch kv["variant"]?.lowercased() {
        case "dark": dark = true
        case "light": dark = false
        default: dark = Style.luminance(hex(bg)) < 0.2
        }
        var s = ThemeSlots()
        (s.bg, s.fg, s.comment, s.accent) = (bg, fg, c("base03"), c("base0d"))
        (s.red, s.orange, s.yellow, s.green) = (c("base08"), c("base09"), c("base0a"), c("base0b"))
        (s.cyan, s.blue, s.purple) = (c("base0c"), c("base0d"), c("base0e"))
        return fromFile(name(kv["name"]) ?? name(kv["scheme"]) ?? stem, dark: dark, s)
    }

    // MARK: Helix TOML

    /// lide capture -> Helix scope (a missing scope falls back to its parent, as in Helix).
    private static let helixScopes: [String: String] = [
        "keyword": "keyword", "string": "string", "string.escape": "constant.character.escape", "string.special": "string.special",
        "function": "function", "function.method": "function.method", "type": "type", "comment": "comment", "number": "constant.numeric",
        "boolean": "constant.builtin.boolean", "constant": "constant", "variable": "variable", "variable.parameter": "variable.parameter",
        "property": "variable.other.member", "operator": "operator", "punctuation": "punctuation", "punctuation.bracket": "punctuation.bracket",
        "tag": "tag", "attribute": "attribute", "escape": "constant.character.escape", "constructor": "constructor", "label": "label",
        "module": "namespace", "namespace": "namespace",
    ]

    /// Helix theme: scope = "color" or { fg = "color", bg = ... }, colors are "#hex" or names from [palette].
    /// `inherits` is used only when it names a built-in theme ("onedark" -> One Dark); else it is ignored.
    static func parseHelix(_ text: String, name stem: String) throws -> Pal {
        let values = try TOML.parse(text)
        var palette: [String: UInt32] = [:]
        for (k, v) in values where k.hasPrefix("palette.") { if case .str(let s) = v, let c = hexColor(s) { palette[String(k.dropFirst(8))] = c } }
        func color(_ s: String) -> UInt32? { palette[s] ?? (s.hasPrefix("#") ? hexColor(s) : nil) }
        func look(_ scope: String, _ attr: String) -> UInt32? {
            var k = Substring(scope)
            while true {
                switch values[String(k)] {
                case .str(let s)? where attr == "fg": if let c = color(s) { return c }
                case .table(let t)?: if let c = t[attr].flatMap(color) { return c }
                default: break
                }
                if case .str(let s)? = values[k + "." + attr], let c = color(s) { return c } // [scope] table form
                guard let dot = k.lastIndex(of: ".") else { return nil }
                k = k[..<dot]
            }
        }
        func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        var inherit: Pal?
        if case .str(let s)? = values["inherits"] { inherit = builtin.first { key($0.name) == key(s) } }
        var s = ThemeSlots()
        s.bg = look("ui.background", "bg")
        s.fg = look("ui.text", "fg")
        s.comment = look("comment", "fg")
        s.red = look("error", "fg")
        s.yellow = look("warning", "fg")
        s.green = look("diff.plus", "fg")
        s.blue = look("function", "fg")
        s.purple = look("keyword", "fg")
        s.cyan = look("operator", "fg")
        s.orange = look("constant.numeric", "fg")
        for (capture, scope) in helixScopes { if let c = look(scope, "fg") { s.syntax[capture] = c } }
        guard !s.isEmpty || inherit != nil else { throw fail("no colors found") }
        let dark = s.bg.map { Style.luminance(hex($0)) < 0.2 } ?? inherit?.dark ?? true
        return fromFile(stem, dark: dark, s, inherit: inherit)
    }
}

/// The part of TOML that Helix themes use: [table] headers, key = "string" | { k = "v", ... } | [array] | number | bool.
/// Keys are flattened with dots ("ui.background", "palette.red"). Inline tables keep only their string values.
enum TOML {
    enum Value: Equatable { case str(String), table([String: String]), other }

    static func parse(_ text: String) throws -> [String: Value] {
        var out: [String: Value] = [:], section = ""
        var pending = "", start = 0, depth = 0
        for (i, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            guard let (code, d) = scan(raw) else { throw ThemeFileError(reason: "line \(i + 1): a quote is not closed") }
            if pending.isEmpty { start = i + 1 }
            pending += (pending.isEmpty ? "" : " ") + code
            depth += d
            if depth > 0 && i + 1 - start < 100 { continue } // a value over several lines
            defer { pending = ""; depth = 0 }
            let line = pending.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            func bad(_ why: String) -> ThemeFileError { ThemeFileError(reason: "line \(start): \(why)") }
            guard depth == 0 else { throw bad("a bracket is not closed") }
            if line.hasPrefix("[") {
                guard line.hasSuffix("]") else { throw bad("bad table header") }
                section = key(line.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")))
                continue
            }
            guard let eq = top(line[...], "=") else { throw bad("expected key = value") }
            let k = key(String(line[..<eq])), v = String(line[line.index(after: eq)...])
            guard !k.isEmpty else { throw bad("empty key") }
            guard let value = parseValue(v) else { throw bad("bad value") }
            out[section.isEmpty ? k : section + "." + k] = value
        }
        if !pending.isEmpty { throw ThemeFileError(reason: "line \(start): a bracket is not closed") }
        return out
    }

    /// Quotes dropped, dots kept: "diagnostic.info".underline -> diagnostic.info.underline.
    private static func key(_ s: String) -> String { s.filter { $0 != "\"" && $0 != "'" }.trimmingCharacters(in: .whitespaces) }

    private static func parseValue(_ raw: String) -> Value? {
        let v = raw.trimmingCharacters(in: .whitespaces)
        guard let first = v.first else { return nil }
        if first == "\"" || first == "'" {
            guard let (s, rest) = string(v[...]), rest.allSatisfy(\.isWhitespace) else { return nil }
            return .str(s)
        }
        if first == "{" {
            guard v.hasSuffix("}"), v.count >= 2 else { return nil }
            var t: [String: String] = [:]
            for part in split(v.dropFirst().dropLast()) where !part.allSatisfy(\.isWhitespace) {
                guard let eq = top(part, "=") else { return nil }
                let val = part[part.index(after: eq)...].drop(while: \.isWhitespace)
                if let q = val.first, q == "\"" || q == "'" {
                    guard let (s, rest) = string(val), rest.allSatisfy(\.isWhitespace) else { return nil }
                    t[key(String(part[..<eq]))] = s
                }
            }
            return .table(t)
        }
        if first == "[" { return v.hasSuffix("]") ? .other : nil }
        if v == "true" || v == "false" || first.isNumber || first == "-" || first == "+" { return .other }
        return nil
    }

    /// A quoted string at the start of s, and what follows it. nil: not closed.
    private static func string(_ s: Substring) -> (String, Substring)? {
        guard let q = s.first else { return nil }
        var out = "", i = s.index(after: s.startIndex)
        while i < s.endIndex {
            let c = s[i]
            if c == q { return (out, s[s.index(after: i)...]) }
            if c == "\\" && q == "\"" {
                i = s.index(after: i)
                guard i < s.endIndex else { return nil }
                out.append(s[i])
            } else {
                out.append(c)
            }
            i = s.index(after: i)
        }
        return nil
    }

    /// The first `ch` outside quotes and brackets.
    private static func top(_ s: Substring, _ ch: Character) -> String.Index? {
        var quote: Character?, depth = 0, escaped = false
        for i in s.indices {
            let c = s[i]
            if let q = quote {
                if escaped { escaped = false } else if c == "\\" && q == "\"" { escaped = true } else if c == q { quote = nil }
            } else if c == "\"" || c == "'" { quote = c }
            else if c == "[" || c == "{" { depth += 1 }
            else if c == "]" || c == "}" { depth -= 1 }
            else if c == ch && depth == 0 { return i }
        }
        return nil
    }

    /// Parts split at commas outside quotes and brackets.
    private static func split(_ s: Substring) -> [Substring] {
        var parts: [Substring] = [], rest = s
        while let i = top(rest, ",") { parts.append(rest[..<i]); rest = rest[rest.index(after: i)...] }
        return parts + [rest]
    }

    /// The line without its comment, and how many brackets it leaves open. nil: a quote is not closed.
    private static func scan(_ line: Substring) -> (String, Int)? {
        var quote: Character?, depth = 0, escaped = false
        for i in line.indices {
            let c = line[i]
            if let q = quote {
                if escaped { escaped = false } else if c == "\\" && q == "\"" { escaped = true } else if c == q { quote = nil }
            } else if c == "\"" || c == "'" { quote = c }
            else if c == "#" { return (String(line[..<i]), depth) }
            else if c == "[" || c == "{" { depth += 1 }
            else if c == "]" || c == "}" { depth -= 1 }
        }
        return quote == nil ? (String(line), depth) : nil
    }
}

/// Watches the themes folder, or its nearest parent that exists, so a folder made later is seen too. Changes inside it call onChange (debounced, on main).
final class ThemeFolder {
    let dir: URL
    private let watcher = DiskWatcher()
    private var pending: DispatchWorkItem?
    private var target = "" // dir's real path, set in watch()

    init(_ dir: URL, onChange: @escaping () -> Void) {
        self.dir = dir.standardizedFileURL
        watcher.onChange = { [weak self] paths in
            guard let self, paths.contains(where: self.isInside) else { return }
            self.pending?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.watch(); onChange() }
            self.pending = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
        }
        watch()
    }

    func watch() {
        let fm = FileManager.default
        var d = dir, rest: [String] = []
        while !fm.fileExists(atPath: d.path) && d.path != "/" { rest.insert(d.lastPathComponent, at: 0); d = d.deletingLastPathComponent() }
        // FSEvents reports real paths: ~/.config may be a dotfiles symlink, /var is /private/var
        let real = realpath(d.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? d.path
        target = ([real] + rest).joined(separator: "/")
        watcher.watch(rest.count <= 2 ? [d.path] : []) // the folder or a near parent, not all of ~
    }

    func stop() { pending?.cancel(); watcher.stop() }

    private func isInside(_ path: String) -> Bool { path == target || path.hasPrefix(target + "/") }
}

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
