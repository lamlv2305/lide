import AppKit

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
