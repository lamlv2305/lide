import Foundation

/// Enter: keep the line's indent, one level more after a block opener, and split an empty {|} pair onto three lines.
/// The line text decides (the tree is broken while typing, e.g. "def f():" has no body yet); the tree only says
/// whether the opener is code or sits in a string or comment.
extension Indent {
    /// Line-start words and line-end words that open a block, per language (brackets open one everywhere).
    private static let starts: [Lang: Set<String>] = [
        .ruby: ["def", "class", "module", "if", "unless", "while", "until", "case", "begin", "for", "else", "elsif", "when", "rescue", "ensure"],
        .lua: ["function", "else", "elseif", "repeat"],
    ]
    private static let ends: [Lang: Set<String>] = [.ruby: ["do"], .lua: ["then", "do"], .bash: ["then", "do", "else", "in"]]

    /// The text to insert for Enter at r, and where the caret goes inside it (UTF-16, before line-ending conversion).
    static func newline(_ s: NSString, _ r: NSRange, unit: String, lang: Lang?, isCode: (Int) -> Bool) -> (text: String, caret: Int) {
        let lineStart = s.lineRange(for: NSRange(location: r.location, length: 0)).location
        let head = s.substring(with: NSRange(location: lineStart, length: r.location - lineStart))
        let base = String(head.prefix { $0 == " " || $0 == "\t" })
        let plain = "\n" + base
        var last = r.location - 1 // last character of the line before the caret that is not a space
        while last >= lineStart, [32, 9].contains(s.character(at: last)) { last -= 1 }
        guard last >= lineStart, isCode(last) else { return (plain, (plain as NSString).length) }
        let c = s.character(at: last), words = head.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        let opens: Bool
        switch c {
        case 123, 91, 40: opens = true // { [ (
        case 58: opens = lang == .python || lang == .yaml // :
        default:
            guard let lang, let first = words.first, words.last != "end" else { opens = false; break } // "def f; end" closes itself
            opens = starts[lang]?.contains(first) == true || ends[lang]?.contains(words.last!) == true
                || (lang == .ruby && head.range(of: #"\bdo\s*\|[^|]*\|$"#, options: .regularExpression) != nil) // each do |x|
                || (lang == .lua && head.range(of: #"\bfunction\b[^()]*\([^()]*\)$"#, options: .regularExpression) != nil) // local f = function(a)
        }
        guard opens else { return (plain, (plain as NSString).length) }
        let inner = plain + unit
        let next: unichar? = NSMaxRange(r) < s.length ? s.character(at: NSMaxRange(r)) : nil
        if let next, Pairs.closer[c] == next, Pairs.closers.contains(next) { return (inner + plain, (inner as NSString).length) } // {|}
        return (inner, (inner as NSString).length)
    }
}
