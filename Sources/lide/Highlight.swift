import AppKit

/// Editor colors. Dynamic: they follow the system light/dark appearance through Style (Zed One Dark / One Light).
enum Theme {
    static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
    }
    private static func syn(_ capture: String) -> NSColor { Style.dyn { $0.color(for: capture) } }
    static let background = Style.dyn { $0.bg }
    static let text = Style.dyn { $0.fg }
    static let selection = Style.dyn { $0.selection }
    static let keyword = syn("keyword")
    static let string = syn("string")
    static let comment = syn("comment")
    static let number = syn("number")
    static let type = syn("type")
    static let function = syn("function")
    static let constant = syn("constant")
    static let variable = syn("variable")
    static let tag = syn("tag")
    static let heading = syn("keyword")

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
    static let num = Rule(#"\b(?:0[xX][0-9a-fA-F_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#, Theme.number)
    // comments and strings in one pass, so "//" inside a string stays a string
    static let jsText = Rule(#"(//[^\n]*|/\*[\s\S]*?\*/)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`)"#, Theme.comment, Theme.string)

    static let md: [Rule] = [
        Rule(#"^\s*(?:[-*+]|\d+\.)\s"#, Theme.type, lines: true),
        Rule(#"\[[^\]\n]*\]\([^)\n]*\)"#, Theme.keyword),
        Rule(#"(?<!\*)\*[^*\n]+\*(?!\*)|\b_[^_\n]+_\b"#, Theme.keyword),
        Rule(#"\*\*[^*\n]+\*\*"#, Theme.number),
        Rule(#"^#{1,6}\s.*$"#, Theme.heading, lines: true),
        Rule(#"`[^`\n]+`"#, Theme.string),
        Rule(#"^```[\s\S]*?^```"#, Theme.string, lines: true),
    ]

    // JSON (jsonc comments allowed). Key rule last: later rules win.
    static let json: [Rule] = [
        num,
        Rule(#"\b(?:true|false|null)\b"#, Theme.constant),
        jsText,
        Rule(#"("(?:\\.|[^"\\\n])*")\s*:"#, Theme.variable),
    ]

    // YAML: "#" starts a comment only at line start or after a space; keys colored last.
    static let yaml: [Rule] = [
        num,
        Rule(#"(?<=:\s|-\s|^)\s*(?:true|false|null|yes|no|on|off|~)\s*$"#, Theme.constant, lines: true),
        Rule(#"[&*][\w-]+"#, Theme.type), // anchors and aliases
        Rule(#"^(?:---|\.\.\.)\s*$"#, Theme.keyword, lines: true),
        Rule(#"((?:^|(?<=\s))#[^\n]*)|("(?:\\.|[^"\\\n])*"|'(?:''|[^'\n])*')"#, Theme.comment, Theme.string, lines: true),
        Rule(#"^[ \t]*(?:-[ \t]+)?("[^"\n]*"|'[^'\n]*'|[^\s#'"][^:#\n]*?)[ \t]*:(?=\s|$)"#, Theme.variable, lines: true),
    ]

    /// Basic colors for languages without a grammar: numbers, keywords, then comments and strings on top (one pass, so a quote in a comment stays a comment).
    private static func basic(_ words: String, line: String, block: Bool = true, singleQuote: Bool = false, extra: [Rule] = []) -> [Rule] {
        let kw = words.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "|")
        let comment = line + "[^\\n]*" + (block ? #"|/\*[\s\S]*?(?:\*/|\z)"# : "") // line: a regex; an unclosed /* runs to the end (no rescan per /*)
        let str = #""(?:\\.|[^"\\\n])*""# + (singleQuote ? #"|'(?:\\.|[^'\\\n])*'"# : "")
        return [num, Rule(#"\b(?:"# + kw + #")\b"#, Theme.keyword)] + extra + [Rule("(" + comment + ")|(" + str + ")", Theme.comment, Theme.string)]
    }
    private static let cWords = "auto break case char const continue default do double else enum extern float for goto if inline int long register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while bool true false NULL"
    private static let preproc = Rule(#"^[ \t]*#[ \t]*\w+"#, Theme.keyword, lines: true)
    static let swift = basic("let var func if else guard return import struct class enum protocol extension for in while repeat switch case default break continue where self Self init deinit nil true false try catch throw throws rethrows async await static private fileprivate internal public open final override mutating inout some any is as typealias associatedtype defer do weak unowned lazy get set willSet didSet subscript convenience required", line: "//")
    static let c = basic(cWords, line: "//", singleQuote: true, extra: [preproc])
    static let cpp = basic(cWords + " class namespace template typename public private protected virtual override new delete this nullptr using try catch throw constexpr noexcept explicit friend operator mutable static_cast dynamic_cast reinterpret_cast const_cast", line: "//", singleQuote: true, extra: [preproc])
    static let python = basic("and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return True try while with yield self", line: "#", block: false, singleQuote: true)
    static let solidity = basic("pragma solidity contract interface library abstract function modifier event emit struct enum mapping address bool string bytes public private internal external view pure payable returns return if else for while do break continue new delete memory storage calldata constant immutable override virtual require revert assert import using is this true false error", line: "//",
                                extra: [Rule(#"\b(?:u?int\d*|bytes\d+)\b"#, Theme.type)])
    static let java = basic("abstract assert boolean break byte case catch char class const continue default do double else enum extends final finally float for if implements import instanceof int interface long native new package private protected public return short static strictfp super switch synchronized this throw throws transient try void volatile while var record true false null", line: "//", singleQuote: true)
    static let lua = basic("and break do else elseif end false for function goto if in local nil not or repeat return then true until while", line: "--", block: false, singleQuote: true)
    static let ruby = basic("alias and begin break case class def defined? do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield require attr_accessor attr_reader", line: "#", block: false, singleQuote: true)
    static let zig = basic("const var fn pub return if else while for switch break continue struct enum union error try catch defer errdefer comptime inline export extern test null undefined true false and or orelse unreachable usingnamespace anytype type", line: "//", block: false)
    static let bash = basic("if then else elif fi case esac for while until do done in function return local export readonly declare exit set unset shift source", line: #"(?<![^\s;|&(])#"#, block: false, singleQuote: true,
                            extra: [Rule(#"\$\{[^}\n]*\}|\$\w+"#, Theme.variable)])

    static func spans(_ s: String, _ lang: Lang) -> [(NSRange, NSColor)] {
        let rules: [Rule] = switch lang {
        case .md: md
        case .json: json
        case .yaml: yaml
        case .go, .rust, .js, .jsx, .ts, .tsx: [] // tree-sitter (see Languages.swift)
        case .swift: swift
        case .c: c
        case .cpp: cpp
        case .python: python
        case .solidity: solidity
        case .java: java
        case .lua: lua
        case .ruby: ruby
        case .zig: zig
        case .bash: bash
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
        guard dl >= 0, dc >= 0, len >= 0, t >= 0 else { break } // a server bug or worse: stop, keep what we have
        let (l, o1) = line.addingReportingOverflow(dl)
        let (c, o2) = (dl == 0 ? col : 0).addingReportingOverflow(dc)
        guard !o1, !o2 else { break }
        line = l; col = c
        guard line < lineStarts.count, t < legend.count else { continue }
        let (loc, o3) = lineStarts[line].addingReportingOverflow(col)
        let (end, o4) = loc.addingReportingOverflow(len)
        guard !o3, !o4, end <= length else { continue } // stale reply: never paint out of range
        out.append((NSRange(location: loc, length: len), legend[t]))
    }
    return out
}

func selfTest() {
    let toks = decodeTokens([0, 0, 3, 0, 0, 1, 2, 4, 1, 0, 0, 5, 2, 0, 0, 5, 0, 9, 0, 0],
                            lineStarts: lineStarts("package x\nfunc main() {}"), legend: ["keyword", "function"], length: 24)
    precondition(toks.map { $0.0 } == [NSRange(location: 0, length: 3), NSRange(location: 12, length: 4), NSRange(location: 17, length: 2)], "decode: \(toks)")
    precondition(toks.map { $0.1 } == ["keyword", "function", "keyword"])

    treeSitterSelfTest()
    lspSelfTest()
    let src = #"func f() { s := "http://x" // note"# + "\n}\n" as NSString
    let goCaps = TSDoc(.go, text: src).highlight(NSRange(location: 0, length: src.length)).map { "\(src.substring(with: $0.0))|\($0.1)" }
    precondition(goCaps.contains("\"http://x\"|string") && goCaps.contains("// note|comment"), "// inside a string stays a string: \(goCaps)")
    syntaxSelfTest()
    searchSelfTest()
    themeSelfTest()
    let porcelain = Data("M  a.go\u{0}?? docs/new.md\u{0}R  src/new.go\u{0}src/old.go\u{0} D gone.go\u{0}UU src/c.go\u{0}A  added.go\u{0}!! node_modules/\u{0}!! .env\u{0}".utf8)
    let (st, ign) = GitStatus.parse(porcelain)
    precondition(ign == ["node_modules", ".env"], "ignored: \(ign)")
    precondition(st == ["a.go": .modified, "docs/new.md": .untracked, "src/new.go": .renamed, "gone.go": .deleted, "src/c.go": .conflict, "added.go": .added], "porcelain: \(st)")
    precondition(GitStatus.folders(st) == ["docs": .untracked, "src": .conflict], "folders: \(GitStatus.folders(st))")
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
    // JSON / YAML colors: the last span covering a spot wins, like paint()
    func color(_ text: String, _ lang: Lang, at needle: String) -> NSColor? {
        let loc = (text as NSString).range(of: needle).location
        return Highlighter.spans(text, lang).last { NSLocationInRange(loc, $0.0) }?.1
    }
    let j = #"{"a": "b: c", "n": 12, "t": true, "u": "http://x"}"#
    precondition(color(j, .json, at: "a\"") == Theme.variable, "json key")
    precondition(color(j, .json, at: "b: c") == Theme.string, "json value with colon stays string")
    precondition(color(j, .json, at: "12") == Theme.number && color(j, .json, at: "true") == Theme.constant, "json num/const")
    precondition(color(j, .json, at: "//x") == Theme.string, "json url is not a comment")
    let y = "url: http://x\nmsg: \"a # b\"\nx: a#b\n- name: v\n\"q k\": 1\n# note: c\nk: v # c\nflag: true\n"
    precondition(color(y, .yaml, at: "url") == Theme.variable, "yaml key")
    precondition(color(y, .yaml, at: "http") != Theme.variable, "yaml value is not a key")
    precondition(color(y, .yaml, at: "# b") == Theme.string, "yaml # inside string")
    precondition(color(y, .yaml, at: "#b") == nil, "yaml a#b is not a comment")
    precondition(color(y, .yaml, at: "name") == Theme.variable, "yaml list key")
    precondition(color(y, .yaml, at: "q k") == Theme.variable, "yaml quoted key")
    precondition(color(y, .yaml, at: "note") == Theme.comment, "yaml comment line")
    precondition(color(y, .yaml, at: "# c") == Theme.comment, "yaml trailing comment")
    precondition(color(y, .yaml, at: "true") == Theme.constant, "yaml bool")
    let sw = "let s = \"// no\" // yes let\nfunc f() { return 42 }\n"
    precondition(color(sw, .swift, at: "let") == Theme.keyword && color(sw, .swift, at: "42") == Theme.number, "swift keyword, number")
    precondition(color(sw, .swift, at: "\"// no\"") == Theme.string && color(sw, .swift, at: "// yes") == Theme.comment, "swift: // in a string is a string, a keyword in a comment is a comment")
    let py = "x = '#a' # c if\n"
    precondition(color(py, .python, at: "'#a'") == Theme.string && color(py, .python, at: "# c") == Theme.comment, "python # in a string, comment")
    precondition(color("echo \"$HOME\" $PATH\n", .bash, at: "$PATH") == Theme.variable, "bash variable")
    precondition(color("n=${#a[@]} # c\n", .bash, at: "a[@]") != Theme.comment && color("n=${#a[@]} # c\n", .bash, at: "# c") == Theme.comment, "bash: # in ${#a} is not a comment")
    precondition(color("int x; /* open\nint y;\n", .c, at: "int y") == Theme.comment, "c: unclosed /* runs to the end")
    precondition(color("uint256 x; // a\n", .solidity, at: "uint256") == Theme.type, "solidity uint type")
    // indentation
    let tabs = "func f() {\n\tif x {\n\t\ty()\n\n\t}\n}\n" as NSString
    precondition(Indent.detect(tabs, tab: 4)! == (true, 4), "detect tabs")
    precondition(Indent.detect("a:\n  b:\n    c: 1\n  d: 2\n" as NSString, tab: 4)! == (false, 2), "detect 2 spaces")
    precondition(Indent.detect("class A {\n    f() {\n        /**\n         * doc\n         */\n        x()\n    }\n}\n" as NSString, tab: 4)! == (false, 4), "detect 4 spaces despite * comment")
    precondition(Indent.detect("a\nb\n" as NSString, tab: 4) == nil, "nothing indented")
    let lines = (tabs as String).split(separator: "\n", omittingEmptySubsequences: false).map { l -> Int? in
        let s = String(l) as NSString
        return Indent.columns(s, line: NSRange(location: 0, length: s.length), tab: 4)
    }
    precondition(Indent.fill(lines) == [0, 4, 8, 8, 4, 0, 0], "blank line inside block keeps its guides: \(Indent.fill(lines))")
    precondition(Indent.column(" \tx" as NSString, from: 0, to: 2, tab: 4) == 4, "tab jumps to stop")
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
    // streaming open: cuts land after a newline or before a lead byte, slices rebuild the same line starts
    let bytes = Data("ab\ncafé\n日本語\nxyz".utf8)
    precondition(Doc.cutEnd(bytes) == 19, "cut after the last newline: \(Doc.cutEnd(bytes))")
    precondition(Doc.cutEnd(Data("日本語".utf8.prefix(8))) == 6, "cut before an unfinished character")
    precondition(Doc.cutEnd(Data("日本語".utf8)) == 9, "complete characters stay")
    let lossy = Doc.decode(Data([0x61, 0xFF, 0x62]))
    precondition(lossy.text as String == "a\u{FFFD}b" && !lossy.valid && Doc.decode(Data("é".utf8)).valid, "lossy decode")
    var col = 0
    let txt = "a\n\tb\n日本語\nz" as NSString
    let one = Doc.scan(txt, base: 0, tab: 4, col: &col)
    precondition(one.starts == lineStarts(txt as String).dropFirst().map { $0 } && one.widest == 6, "scan: \(one)")
    // search
    let rgLine = Data(#"{"type":"match","data":{"path":{"text":"/r/a/b.go"},"lines":{"text":"x := \"héllo\" + target\n"},"line_number":7,"absolute_offset":0,"submatches":[{"match":{"text":"target"},"start":17,"end":23}]}}"#.utf8)
    let hit = Ripgrep.parse(rgLine, root: "/r")
    precondition(hit == Hit(path: "a/b.go", line: 7, col: 16, len: 6, text: "x := \"héllo\" + target\n"), "rg parse: \(String(describing: hit))")
    precondition(Ripgrep.parse(Data(#"{"type":"begin","data":{}}"#.utf8), root: "/r") == nil)
    precondition(Ripgrep.rank(["src/main.go", "docs/domain.md", "main.go", "x/m_a_i_n.txt", "other.go"], "main")
                 == ["main.go", "src/main.go", "docs/domain.md", "x/m_a_i_n.txt"], "rank: \(Ripgrep.rank(["src/main.go", "docs/domain.md", "main.go", "x/m_a_i_n.txt", "other.go"], "main"))")
    print("selftest ok")
}
