import AppKit

/// Colors from VS Code's "Andromeda Colorizer" theme (eliverlara.andromeda).
enum Theme {
    static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
    }
    static let background = hex(0x23262E)
    static let text = hex(0xD5CED9)
    static let selection = hex(0x264F78) // VS Code dark default; the theme sets none
    static let keyword = hex(0xC74DED)
    static let string = hex(0x96E072)
    static let comment = hex(0xA0A1A7, 0.8)
    static let number = hex(0xF39C12)
    static let type = hex(0xFFE66D)
    static let function = hex(0xFFE66D)
    static let constant = hex(0xEE5D43)
    static let variable = hex(0x00E8C6)
    static let tag = hex(0xF92672)
    static let heading = hex(0xFF00AA)

    /// Color for an LSP semantic token type. nil = leave the base color.
    static func token(_ t: String) -> NSColor? {
        switch t {
        case "keyword", "modifier": keyword
        case "string", "regexp": string
        case "comment": comment
        case "number": number
        case "type", "class", "interface", "struct", "enum", "typeParameter": type
        case "function", "method", "macro", "decorator": function
        case "enumMember": constant
        case "variable", "parameter", "property": variable
        default: nil
        }
    }
}

/// Instant regex coloring. LSP tokens are painted on top when a server answers.
struct Rule {
    let re: NSRegularExpression
    let colors: [NSColor] // whole match if the pattern has no groups, else one color per group

    init(_ pattern: String, _ colors: NSColor..., lines: Bool = false) {
        re = try! NSRegularExpression(pattern: pattern, options: lines ? [.anchorsMatchLines] : [])
        self.colors = colors
    }
}

enum Highlighter {
    static let call = Rule(#"\b([A-Za-z_$][\w$]*)(?=\s*\()"#, Theme.function)
    static let num = Rule(#"\b(?:0[xX][0-9a-fA-F_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#, Theme.number)
    // comments and strings in one pass, so "//" inside a string stays a string
    static let goText = Rule(#"(//[^\n]*|/\*[\s\S]*?\*/)|("(?:\\.|[^"\\\n])*"|`[^`]*`|'(?:\\.|[^'\\\n])*')"#, Theme.comment, Theme.string)
    static let jsText = Rule(#"(//[^\n]*|/\*[\s\S]*?\*/)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`)"#, Theme.comment, Theme.string)

    static let go: [Rule] = [
        num, call,
        Rule(#"\b(?:bool|byte|complex64|complex128|error|float32|float64|int|int8|int16|int32|int64|rune|string|uint|uint8|uint16|uint32|uint64|uintptr|any|comparable)\b"#, Theme.type),
        Rule(#"\b(?:true|false|nil|iota)\b"#, Theme.constant),
        Rule(#"\b(?:break|case|chan|const|continue|default|defer|else|fallthrough|for|func|go|goto|if|import|interface|map|package|range|return|select|struct|switch|type|var)\b"#, Theme.keyword),
        goText,
    ]

    static let js: [Rule] = [
        num, call,
        Rule(#"</?([A-Za-z][\w.]*)(?=[\s/>])"#, Theme.tag), // JSX tags
        Rule(#"\b(?:true|false|null|undefined|this|NaN|Infinity)\b"#, Theme.constant),
        Rule(#"\b(?:as|async|await|break|case|catch|class|const|continue|debugger|default|delete|do|else|enum|export|extends|finally|for|from|function|if|implements|import|in|instanceof|interface|let|new|of|private|protected|public|readonly|return|static|super|switch|throw|try|type|typeof|var|void|while|with|yield)\b"#, Theme.keyword),
        jsText,
    ]

    static let md: [Rule] = [
        Rule(#"^\s*(?:[-*+]|\d+\.)\s"#, Theme.type, lines: true),
        Rule(#"\[[^\]\n]*\]\([^)\n]*\)"#, Theme.keyword),
        Rule(#"(?<!\*)\*[^*\n]+\*(?!\*)|\b_[^_\n]+_\b"#, Theme.keyword),
        Rule(#"\*\*[^*\n]+\*\*"#, Theme.number),
        Rule(#"^#{1,6}\s.*$"#, Theme.heading, lines: true),
        Rule(#"`[^`\n]+`"#, Theme.string),
        Rule(#"^```[\s\S]*?^```"#, Theme.string, lines: true),
    ]

    static let yaml: [Rule] = [
        num,
        Rule(#"^[ \t]*(?:-[ \t]+)?([^\s#:'"\-][^:#\n]*?)[ \t]*:(?=[ \t]|$)"#, Theme.variable, lines: true), // keys
        Rule(#"\b(?:true|false|True|False|null|Null|~)\b"#, Theme.constant),
        Rule(#"[&*][\w-]+|^(?:---|\.\.\.)$"#, Theme.keyword, lines: true), // anchors, aliases, document markers
        Rule(#"((?<!\S)#[^\n]*)|("(?:\\.|[^"\\\n])*"|'(?:''|[^'\n])*')"#, Theme.comment, Theme.string),
    ]

    static func spans(_ s: String, _ lang: Lang) -> [(NSRange, NSColor)] {
        let rules: [Rule] = switch lang {
        case .go: go
        case .md: md
        case .yaml: yaml
        default: js
        }
        let full = NSRange(location: 0, length: (s as NSString).length)
        var out: [(NSRange, NSColor)] = []
        for rule in rules {
            rule.re.enumerateMatches(in: s, range: full) { m, _, _ in
                guard let m else { return }
                if m.numberOfRanges == 1 { out.append((m.range, rule.colors[0])); return }
                for g in 1..<m.numberOfRanges where m.range(at: g).location != NSNotFound {
                    out.append((m.range(at: g), rule.colors[g - 1]))
                }
            }
        }
        return out
    }
}

/// UTF-16 offset of each line start; LSP positions are UTF-16, same as NSString.
func lineStarts(_ s: String) -> [Int] {
    let ns = s as NSString
    var r = [0]
    var buf = [unichar](repeating: 0, count: 65536)
    var done = 0
    while done < ns.length {
        let len = min(buf.count, ns.length - done)
        ns.getCharacters(&buf, range: NSRange(location: done, length: len))
        for i in 0..<len where buf[i] == 10 { r.append(done + i + 1) }
        done += len
    }
    return r
}

/// Decode LSP delta-encoded tokens: [deltaLine, deltaStart, length, type, modifiers] * n.
func decodeTokens(_ data: [Int], lineStarts: [Int], legend: [String], length: Int) -> [(NSRange, String)] {
    var out: [(NSRange, String)] = []
    var line = 0, col = 0, i = 0
    while i + 4 < data.count {
        let dl = data[i], dc = data[i + 1], len = data[i + 2], t = data[i + 3]
        i += 5
        line += dl
        col = dl == 0 ? col + dc : dc
        guard line < lineStarts.count, t < legend.count else { continue }
        let loc = lineStarts[line] + col
        guard loc + len <= length else { continue } // stale reply: never paint out of range
        out.append((NSRange(location: loc, length: len), legend[t]))
    }
    return out
}

func selfTest() {
    let toks = decodeTokens([0, 0, 3, 0, 0, 1, 2, 4, 1, 0, 0, 5, 2, 0, 0, 5, 0, 9, 0, 0],
                            lineStarts: lineStarts("package x\nfunc main() {}"), legend: ["keyword", "function"], length: 24)
    precondition(toks.map { $0.0 } == [NSRange(location: 0, length: 3), NSRange(location: 12, length: 4), NSRange(location: 17, length: 2)], "decode: \(toks)")
    precondition(toks.map { $0.1 } == ["keyword", "function", "keyword"])

    let src = #"s := "http://x" // note"#
    let spans = Highlighter.spans(src, .go)
    let ns = src as NSString
    let last = { (word: String) in spans.last { ns.substring(with: $0.0).contains(word) }?.1 }
    precondition(last("http") == Theme.string, "// inside a string must stay a string")
    precondition(last("note") == Theme.comment)
    let y = "name: \"a # b\" # note\n- port: 80\n"
    let ys = Highlighter.spans(y, .yaml), yn = y as NSString
    let ylast = { (word: String) in ys.last { yn.substring(with: $0.0) == word }?.1 }
    precondition(Lang(URL(fileURLWithPath: "a.yml")) == .yaml, "yml is yaml")
    precondition(ylast("name") == Theme.variable && ylast("port") == Theme.variable, "yaml keys: \(ys)")
    precondition(ylast("\"a # b\"") == Theme.string && ylast("# note") == Theme.comment, "yaml # in string: \(ys)")
    let porcelain = Data("M  a.go\u{0}?? docs/new.md\u{0}R  src/new.go\u{0}src/old.go\u{0} D gone.go\u{0}UU src/c.go\u{0}A  added.go\u{0}!! node_modules/\u{0}!! .env\u{0}".utf8)
    let (st, ign) = GitStatus.parse(porcelain)
    precondition(ign == ["node_modules", ".env"], "ignored: \(ign)")
    precondition(st == ["a.go": .modified, "docs/new.md": .untracked, "src/new.go": .renamed, "gone.go": .deleted, "src/c.go": .conflict, "added.go": .added], "porcelain: \(st)")
    precondition(GitStatus.folders(st) == ["docs": .untracked, "src": .conflict], "folders: \(GitStatus.folders(st))")
    // column block indent
    let bt = NSTextView()
    let ind = String(repeating: " ", count: Prefs.tabSize) // one indent step
    bt.string = "a => 1\nbb => 2\nc\n"
    let col = { (a: Int, b: Int, c: Int) in [NSRange(location: a, length: 2), NSRange(location: b, length: 2), NSRange(location: c, length: 0)].map { NSValue(range: $0) } }
    bt.selectedRanges = col(2, 10, 15)
    precondition(indentBlock(bt, out: false) && bt.string == "a \(ind)=> 1\nbb \(ind)=> 2\nc\n", "block indent: \(bt.string)")
    precondition(bt.selectedRanges.map(\.rangeValue) == [NSRange(location: 2 + ind.count, length: 2), NSRange(location: 10 + 2 * ind.count, length: 2)], "block keeps selection")
    _ = indentBlock(bt, out: true)
    precondition(bt.string == "a => 1\nbb => 2\nc\n", "block outdent: \(bt.string)")
    bt.selectedRanges = [NSValue(range: NSRange(location: 0, length: 3))]
    precondition(!indentBlock(bt, out: false), "one-line selection: normal Tab")
    // whole-line indent
    bt.string = "a\n\n  b\nc\n"
    bt.setSelectedRange(NSRange(location: 0, length: 6)) // "a" through "  b", empty line between
    precondition(indentBlock(bt, out: false) && bt.string == "\(ind)a\n\n\(ind)  b\nc\n", "line indent: \(bt.string)")
    precondition(bt.selectedRange() == NSRange(location: 0, length: 6 + 2 * ind.count), "line indent keeps lines selected: \(bt.selectedRange())")
    _ = indentBlock(bt, out: true)
    precondition(bt.string == "a\n\n  b\nc\n" && bt.selectedRange() == NSRange(location: 0, length: 6), "line outdent: \(bt.string) \(bt.selectedRange())")
    bt.string = "x\n\tfoo\n"
    bt.setSelectedRange(NSRange(location: 4, length: 0)) // caret inside "\tfoo"
    precondition(indentBlock(bt, out: true) && bt.string == "x\nfoo\n" && bt.selectedRange().location == 3, "caret outdent: \(bt.string)")
    bt.setSelectedRange(NSRange(location: 3, length: 0))
    precondition(!indentBlock(bt, out: false), "caret: normal Tab")
    // change bars
    let base = [1, 2, 3, 4, 5]
    precondition(lineDiff(base, [1, 2, 3, 4, 5]) == LineMarks())
    precondition(lineDiff(base, [9, 1, 2, 3, 4, 5]).added == IndexSet([0]))
    precondition(lineDiff(base, [1, 2, 7, 4, 5]).modified == IndexSet([2]))
    precondition(lineDiff(base, [1, 4, 5]).deleted == IndexSet([1]))
    let mixed = lineDiff(base, [1, 8, 3, 4, 5, 6, 6])
    precondition(mixed.modified == IndexSet([1]) && mixed.added == IndexSet([5, 6]), "mixed: \(mixed)")
    precondition(hashLines("a\r\nb\r\n").count == 3, "CRLF lines")
    precondition(lineDiff([1, 2, 3], [1]).deleted == IndexSet([0]), "delete at end")
    var mk = LineMarks(added: [1, 5], modified: [3], deleted: [8])
    mk.edit(lines: 2..<2, becomes: 2) // two new lines inserted at line 2
    precondition(mk == LineMarks(added: [1, 7], modified: [5], deleted: [10]), "marks shift down: \(mk)")
    mk.edit(lines: 5..<7, becomes: 0) // lines 5 and 6 removed
    precondition(mk == LineMarks(added: [1, 5], modified: [], deleted: [8]), "marks shift up: \(mk)")
    // line starts kept in place match a full rescan
    let doc = Doc(url: URL(fileURLWithPath: "/tmp/x.go"), text: "a\nbb\n\nccc\n")
    _ = doc.starts
    let ts = doc.textView.textStorage!
    var rng = SystemRandomNumberGenerator()
    for _ in 0..<300 {
        let len = ts.length
        let loc = Int.random(in: 0...len, using: &rng)
        let del = Int.random(in: 0...min(3, len - loc), using: &rng)
        let ins = ["", "x", "\n", "a\nb", "\n\n"].randomElement(using: &rng)!
        ts.replaceCharacters(in: NSRange(location: loc, length: del), with: ins)
        precondition(doc.starts == lineStarts(ts.string), "line starts drifted after edit")
    }
    // search
    let rgLine = Data(#"{"type":"match","data":{"path":{"text":"/r/a/b.go"},"lines":{"text":"x := \"héllo\" + target\n"},"line_number":7,"absolute_offset":0,"submatches":[{"match":{"text":"target"},"start":17,"end":23}]}}"#.utf8)
    let hit = Ripgrep.parse(rgLine, root: "/r")
    precondition(hit == Hit(path: "a/b.go", line: 7, col: 16, len: 6, text: "x := \"héllo\" + target\n"), "rg parse: \(String(describing: hit))")
    precondition(Ripgrep.parse(Data(#"{"type":"begin","data":{}}"#.utf8), root: "/r") == nil)
    precondition(Ripgrep.rank(["src/main.go", "docs/domain.md", "main.go", "x/m_a_i_n.txt", "other.go"], "main")
                 == ["main.go", "src/main.go", "docs/domain.md", "x/m_a_i_n.txt"], "rank: \(Ripgrep.rank(["src/main.go", "docs/domain.md", "main.go", "x/m_a_i_n.txt", "other.go"], "main"))")
    print("selftest ok")
}
