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
