import Foundation

func treeSitterSelfTest() {
    func caps(_ d: TSDoc, _ t: NSString) -> [String] {
        d.highlight(NSRange(location: 0, length: t.length)).map { "\(t.substring(with: $0.0))|\($0.1)" }
    }
    // (lang, source, expected captures, edit: old text -> new text, expected capture after edit)
    let cases: [(TSLang, String, [String], String, String, String)] = [
        (.go, "package main\nfunc main() {\n\tprintln(\"hi\")\n}\n", ["func|keyword", "\"hi\"|string", "println|function.builtin"], "\"hi\"", "42", "42|number"),
        (.rust, "fn main() {\n    let s = \"hi\";\n}\n", ["fn|keyword", "\"hi\"|string"], "\"hi\"", "7", "7|constant.builtin"),
        (.js, "const s = \"\u{1F600}\"; function f() { return 1 }\n", ["const|keyword", "\"\u{1F600}\"|string", "function|keyword", "f|function"], "1 }", "2 }", "2|number"),
        (.ts, "interface A { x: number }\nconst s: string = \"a\";\n", ["interface|keyword", "const|keyword", "\"a\"|string"], "\"a\"", "5", "5|number"),
        (.tsx, "const a = <div className=\"x\">hi</div>;\n", ["const|keyword", "\"x\"|string", "div|tag"], "\"x\"", "3", "3|number"),
        (.python, "def f(x):\n    s = '#a' # c if\n    return None\n", ["def|keyword", "'#a'|string", "# c if|comment", "None|constant.builtin"], "'#a'", "42", "42|number"),
        (.json, #"{"a": "b: c", "n": 12, "t": true, "u": "http://x"}"#, ["\"a\"|string.special.key", "\"b: c\"|string", "12|number", "\"http://x\"|string"], "12", "\"x\"", "\"x\"|string"),
        (.yaml, "url: http://x\nmsg: \"a # b\"\nk: v # c\nflag: true\n", ["url|property", "\"a # b\"|string", "# c|comment", "true|boolean"], "true", "12", "12|number"),
        (.swift, "let s = \"// no\" // yes let\nfunc f() { return 42 }\n", ["let|keyword", "// yes let|comment", "42|number"], "42", "\"x\"", "x|string"), // Swift captures the quotes and the text apart
        (.bash, "echo \"$HOME\" $PATH\nn=${#a[@]} # c\n", ["echo|function", "# c|comment"], "# c", "'q'", "'q'|string"),
        (.java, "class A { int f() { return 1; } }\n", ["class|keyword", "return|keyword", "1|number"], "1;", "\"s\";", "\"s\"|string"),
        (.ruby, "def f(x)\n  y = 'a' # c\n  x\nend\n", ["def|keyword", "'a'|string", "# c|comment"], "'a'", "7", "7|number"),
        (.lua, "local x = 'a' -- c\nfunction f() return 1 end\n", ["local|keyword", "'a'|string", "-- c|comment"], "1 end", "2 end", "2|number"),
        (.zig, "const S = struct {}; // c\npub fn f() u32 { return 0x10; }\n", ["const|keyword", "S|type", "// c|comment", "0x10|number"], "0x10", "\"s\"", "\"s\"|string"),
        (.solidity, "contract C { uint256 x; // a\n function f() public {} }\n", ["contract|keyword", "// a|comment"], "// a", "/* b */", "/* b */|comment"),
    ]
    for (lang, src, want, old, new, wantAfter) in cases {
        precondition(lang.queryCompiles, "\(lang): query did not compile")
        let t = src as NSString
        let d = TSDoc(lang, text: t)
        let got = caps(d, t)
        for w in want { precondition(got.contains(w), "\(lang): missing \(w) in \(got)") }
        let r = t.range(of: old)
        let t2 = t.replacingCharacters(in: r, with: new) as NSString
        d.edit(range: r, newLength: (new as NSString).length, text: t2)
        let after = caps(d, t2)
        precondition(after.contains(wantAfter), "\(lang): missing \(wantAfter) after edit in \(after)")
        precondition(after == caps(TSDoc(lang, text: t2), t2), "\(lang): incremental != fresh parse")
    }
    // multi-line edit: line starts / points stay right, so a later edit still matches a fresh parse
    var s = "const a = 1;\nconst b = 2;\nconst c = 3;\n" as NSString
    let d = TSDoc(.ts, text: s)
    for (old, new) in [("= 2;\n", "= \"x\";\n\n\n"), ("const c", "let c"), ("\"x\"", "")] {
        let r = s.range(of: old)
        s = s.replacingCharacters(in: r, with: new) as NSString
        d.edit(range: r, newLength: (new as NSString).length, text: s)
        precondition(d.highlight(NSRange(location: 0, length: s.length)).map { "\($0.0)\($0.1)" } ==
                     TSDoc(.ts, text: s).highlight(NSRange(location: 0, length: s.length)).map { "\($0.0)\($0.1)" }, "multi-line edit drifted")
    }
    // predicates the new grammars need: Ruby's "not a local" pattern is off, Zig's Lua patterns work as regexes
    let rb = "def f(x)\n  x\nend\n" as NSString
    precondition(!caps(TSDoc(.ruby, text: rb), rb).contains("x|function.method"), "ruby: a bare identifier is not a method")
    let zg = "const lower = 1;\nconst UP = 2;\n" as NSString
    let zc = caps(TSDoc(.zig, text: zg), zg)
    precondition(!zc.contains("lower|type") && zc.contains("UP|constant"), "zig lua-match: \(zc)")
    let sw = "let a = 1 // note\n" as NSString
    precondition(caps(TSDoc(.swift, text: sw), sw).last { $0.hasPrefix("// note|") } == "// note|comment", "@spell must not repaint a comment")
    // checks the regex colors had, now on tree-sitter captures
    func has(_ l: TSLang, _ s: String, _ want: String) -> Bool { let t = s as NSString; return caps(TSDoc(l, text: t), t).contains(want) }
    precondition(has(.bash, "echo \"$HOME\" $PATH\n", "PATH|property") || has(.bash, "echo \"$HOME\" $PATH\n", "$PATH|variable"), "bash variable")
    precondition(!has(.bash, "n=${#a[@]} # c\n", "#a[@]} # c|comment") && has(.bash, "n=${#a[@]} # c\n", "# c|comment"), "bash: # in ${#a} is not a comment")
    precondition(has(.solidity, "contract C { uint256 x; }\n", "uint256|type.builtin") || has(.solidity, "contract C { uint256 x; }\n", "uint256|type"), "solidity uint type")
    precondition(has(.json, #"{"t": true}"#, "true|constant.builtin"), "json true")
    for (key, src) in [("q k", "\"q k\": 1\n"), ("name", "- name: v\n")] {
        let got = caps(TSDoc(.yaml, text: src as NSString), src as NSString)
        precondition(got.contains { $0.hasSuffix("|property") && $0.contains(key) }, "yaml key \(key): \(got)")
    }
    let lu = "if x then end\n" as NSString
    precondition(caps(TSDoc(.lua, text: lu), lu).contains("if|keyword"), "lua @conditional aliased to keyword")
    print("treesitter selftest ok")
}
