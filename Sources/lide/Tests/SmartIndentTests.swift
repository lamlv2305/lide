import AppKit

/// Enter: the text Indent.newline inserts, the tree's string/comment check, and one real Enter through the editor.
func smartIndentSelfTest() {
    func enter(_ before: String, _ after: String = "", _ lang: Lang?, unit: String = "    ", code: Bool = true) -> String {
        let s = (before + after) as NSString
        let (t, caret) = Indent.newline(s, NSRange(location: (before as NSString).length, length: 0), unit: unit, lang: lang, isCode: { _ in code })
        let n = t as NSString
        return n.substring(to: caret) + "|" + n.substring(from: caret)
    }
    let cases: [(String, String, Lang?, String, String)] = [ // before caret, after caret, lang, unit, inserted with | at the caret
        ("func f() {", "}", .go, "\t", "\n\t|\n"),
        ("\tif x {", "", .go, "\t", "\n\t\t|"),
        ("  call(", ")", .js, "  ", "\n    |\n  "),
        ("x = [", "]", .python, "    ", "\n    |\n"),
        ("def f(x):", "", .python, "    ", "\n    |"),
        ("    else:", "", .python, "    ", "\n        |"),
        ("x = 1", "", .python, "    ", "\n|"),
        ("key:", "", .yaml, "  ", "\n  |"),
        ("key: v", "", .yaml, "  ", "\n|"),
        ("a:", "", .go, "\t", "\n|"), // a Go label is not a block
        ("  def f(x)", "", .ruby, "  ", "\n    |"),
        ("  def f; end", "", .ruby, "  ", "\n  |"),
        ("list.each do |x|", "", .ruby, "  ", "\n  |"),
        ("for i = 1, 3 do", "", .lua, "  ", "\n  |"),
        ("local f = function(a)", "", .lua, "  ", "\n  |"),
        ("my_function(a)", "", .lua, "  ", "\n|"), // a call, not a function body
        ("if x; then", "", .bash, "  ", "\n  |"),
        ("int main() {", "", .c, "    ", "\n    |"),
        ("  ", "", .go, "\t", "\n  |"),
    ]
    for (b, a, l, u, want) in cases {
        let got = enter(b, a, l, unit: u)
        precondition(got == want, "enter after \(b.debugDescription) (\(String(describing: l))): \(got.debugDescription), want \(want.debugDescription)")
    }
    precondition(enter("s = \"{", "", .js, code: false) == "\n|", "a { in a string does not indent")

    // the tree's check: an opener in a string or a comment is not code
    for (lang, src, at, want) in [(TSLang.python, "s = 'a:'\n", ":", false), (.python, "def f():\n", ":", true),
                                   (.js, "f() // x {\n", "{", false), (.js, "if (x) {\n", "{", true)] {
        let t = src as NSString
        precondition(TSDoc(lang, text: t).isCode(t.range(of: at).location) == want, "isCode \(lang) \(src.debugDescription)")
    }

    // one real Enter: {|} splits, the caret lands on the middle line, CRLF files keep CRLF
    for crlf in [false, true] {
        let nl = crlf ? "\r\n" : "\n"
        let area = EditorArea()
        let url = URL(fileURLWithPath: NSTemporaryDirectory() + "lide-enter-\(crlf).go")
        try? "func f() {}\(nl)".write(to: url, atomically: true, encoding: .utf8)
        area.open(url)
        let d = area.current!
        let end = Date(timeIntervalSinceNow: 5)
        while (!d.loaded || d.syntax.ts == nil) && Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        d.textView.setSelectedRange(NSRange(location: 10, length: 0))
        _ = area.textView(d.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let want = "func f() {\(nl)\t\(nl)}\(nl)"
        precondition(d.textView.string == want && d.textView.selectedRange().location == 10 + (nl as NSString).length + 1,
                     "enter in {}: \(d.textView.string.debugDescription) caret \(d.textView.selectedRange())")
        try? FileManager.default.removeItem(at: url)
    }
    print("smart indent selftest ok")
}
