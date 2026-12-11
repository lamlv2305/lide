import Foundation
import TreeSitter
import TreeSitterGo
import TreeSitterRust
import TreeSitterJavaScript
import TreeSitterTypeScript
import TreeSitterTSX

/// Thin tree-sitter wrapper. Text is UTF-16 (NSString), so byte offset = NSRange offset * 2.
/// Thread rule: one TSDoc per document; the caller serializes all calls on it.
enum TSLang: CaseIterable {
    case go, rust, js, jsx, ts, tsx

    fileprivate var language: OpaquePointer {
        switch self {
        case .go: return tree_sitter_go()
        case .rust: return tree_sitter_rust()
        case .js, .jsx: return tree_sitter_javascript()
        case .ts: return tree_sitter_typescript()
        case .tsx: return tree_sitter_tsx()
        }
    }
    fileprivate var querySource: String {
        switch self {
        case .go: return tsQueryGo
        case .rust: return tsQueryRust
        case .js: return tsQueryJavaScript
        case .jsx: return tsQueryJSX
        case .ts: return tsQueryTypeScript
        case .tsx: return tsQueryTSX
        }
    }
}

// MARK: queries

fileprivate enum Arg { case capture(UInt32), string(String) }
fileprivate struct Pred {
    enum Op { case eq, match, anyOf }
    var op: Op, negate: Bool, args: [Arg]
    var regex: NSRegularExpression?
}

/// Compiled once per language, then read-only (safe to share between docs and threads).
fileprivate final class Query {
    let q: OpaquePointer
    let names: [String]
    let preds: [[Pred]] // by pattern index

    init?(_ lang: TSLang) {
        var off: UInt32 = 0, err = TSQueryErrorNone
        let src = lang.querySource
        guard let q = src.withCString({ ts_query_new(lang.language, $0, UInt32(strlen($0)), &off, &err) }) else {
            FileHandle.standardError.write("tree-sitter query error \(err) at \(off) (\(lang))\n".data(using: .utf8)!)
            return nil
        }
        self.q = q
        names = (0..<ts_query_capture_count(q)).map { i in
            var n: UInt32 = 0
            return String(cString: ts_query_capture_name_for_id(q, i, &n))
        }
        var all: [[Pred]] = []
        for p in 0..<ts_query_pattern_count(q) {
            var n: UInt32 = 0
            var out: [Pred] = []
            if let steps = ts_query_predicates_for_pattern(q, p, &n) {
                var cur: [Arg] = [], op = ""
                var first = true
                for s in UnsafeBufferPointer(start: steps, count: Int(n)) {
                    switch s.type {
                    case TSQueryPredicateStepTypeDone:
                        if let pr = Query.make(op, cur) { out.append(pr) }
                        cur = []; first = true
                    case TSQueryPredicateStepTypeCapture:
                        cur.append(.capture(s.value_id))
                    default:
                        var l: UInt32 = 0
                        let str = String(cString: ts_query_string_value_for_id(q, s.value_id, &l))
                        if first { op = str; first = false } else { cur.append(.string(str)) }
                    }
                }
            }
            all.append(out)
        }
        preds = all
    }
    deinit { ts_query_delete(q) }

    // Unknown predicates (#set!, #is?, ...) are ignored, which keeps the match.
    private static func make(_ op: String, _ args: [Arg]) -> Pred? {
        let neg = op.hasPrefix("not-")
        switch neg ? String(op.dropFirst(4)) : op {
        case "eq?": return Pred(op: .eq, negate: neg, args: args)
        case "match?":
            guard args.count == 2, case .string(let s) = args[1] else { return nil }
            return Pred(op: .match, negate: neg, args: args, regex: try? NSRegularExpression(pattern: s))
        case "any-of?": return Pred(op: .anyOf, negate: neg, args: args)
        default: return nil
        }
    }

    private static var cache: [TSLang: Query?] = [:]
    private static let lock = NSLock()
    static func get(_ l: TSLang) -> Query? {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[l] { return c }
        let q = Query(l)
        cache[l] = .some(q)
        return q
    }
}
extension TSLang: Hashable {}

// MARK: parser input

/// Feeds tree-sitter UTF-16 chunks straight from the immutable NSString (no full copy).
fileprivate final class Reader {
    var text: NSString
    let buf = UnsafeMutablePointer<UInt16>.allocate(capacity: 4096)
    init(_ t: NSString) { text = t }
    deinit { buf.deallocate() }
}

fileprivate let readChunk: @convention(c) (UnsafeMutableRawPointer?, UInt32, TSPoint, UnsafeMutablePointer<UInt32>?) -> UnsafePointer<CChar>? = { p, byte, _, n in
    let r = Unmanaged<Reader>.fromOpaque(p!).takeUnretainedValue()
    let i = Int(byte / 2), len = r.text.length
    guard i < len else { n?.pointee = 0; return nil }
    var c = min(4096, len - i)
    // do not split a surrogate pair across chunks
    if c > 1, UTF16.isLeadSurrogate(r.text.character(at: i + c - 1)) { c -= 1 }
    r.text.getCharacters(r.buf, range: NSRange(location: i, length: c))
    n?.pointee = UInt32(c * 2)
    return UnsafeRawPointer(r.buf).assumingMemoryBound(to: CChar.self)
}

// MARK: TSDoc

final class TSDoc {
    let lang: TSLang
    private let parser: OpaquePointer
    private let cursor: OpaquePointer
    private var tree: OpaquePointer?
    private let reader: Reader
    private var starts: [Int] = [0] // UTF-16 line starts of the current text, for TSPoint rows
    private let query: Query?

    init(_ lang: TSLang, text: NSString) {
        self.lang = lang
        parser = ts_parser_new()
        cursor = ts_query_cursor_new()
        query = Query.get(lang)
        reader = Reader(text)
        ts_parser_set_language(parser, lang.language)
        starts = TSDoc.lineStarts(text, NSRange(location: 0, length: text.length))
        tree = parse(old: nil)
    }
    deinit {
        if let t = tree { ts_tree_delete(t) }
        ts_query_cursor_delete(cursor)
        ts_parser_delete(parser)
    }

    private func parse(old: OpaquePointer?) -> OpaquePointer? {
        let input = TSInput(payload: Unmanaged.passUnretained(reader).toOpaque(), read: readChunk,
                            encoding: TSInputEncodingUTF16LE, decode: nil)
        return ts_parser_parse(parser, old, input)
    }

    /// UTF-16 offsets of every line start inside r (offset 0 included only when r starts at 0).
    private static func lineStarts(_ t: NSString, _ r: NSRange) -> [Int] {
        var out: [Int] = r.location == 0 ? [0] : []
        var i = r.location
        let end = NSMaxRange(r)
        while i < end {
            if t.character(at: i) == 10 { out.append(i + 1) }
            i += 1
        }
        return out
    }
    private func point(_ off: Int) -> TSPoint {
        var lo = 0, hi = starts.count - 1 // last start <= off
        while lo < hi { let m = (lo + hi + 1) / 2; if starts[m] <= off { lo = m } else { hi = m - 1 } }
        return TSPoint(row: UInt32(lo), column: UInt32((off - starts[lo]) * 2))
    }

    /// The text changed: `range` (in the OLD text) was replaced by `newLength` units; `text` is the whole NEW text.
    /// Reparses incrementally and returns the ranges whose syntax changed (new coordinates).
    @discardableResult
    func edit(range: NSRange, newLength: Int, text: NSString) -> [NSRange] {
        let a = range.location, b = NSMaxRange(range), delta = newLength - range.length
        let sp = point(a), oe = point(b)
        // patch line starts: drop those inside (a, b], shift the rest, add the ones in the new piece
        var head = starts.prefix { $0 <= a }
        let tail = starts.drop { $0 <= b }.map { $0 + delta }
        head.append(contentsOf: TSDoc.lineStarts(text, NSRange(location: a, length: newLength)).filter { $0 > a })
        starts = Array(head) + tail
        let ne = point(a + newLength)
        reader.text = text
        guard let old = tree else { tree = parse(old: nil); return [NSRange(location: 0, length: text.length)] }
        var e = TSInputEdit(start_byte: UInt32(a * 2), old_end_byte: UInt32(b * 2), new_end_byte: UInt32((a + newLength) * 2),
                            start_point: sp, old_end_point: oe, new_end_point: ne)
        ts_tree_edit(old, &e)
        let new = parse(old: old)
        var n: UInt32 = 0
        var out: [NSRange] = []
        if let new, let rs = ts_tree_get_changed_ranges(old, new, &n) {
            for r in UnsafeBufferPointer(start: rs, count: Int(n)) {
                out.append(NSRange(location: Int(r.start_byte / 2), length: Int(r.end_byte - r.start_byte) / 2))
            }
            free(rs)
        }
        ts_tree_delete(old)
        tree = new
        return out
    }

    /// Capture names (e.g. "keyword", "function.method") for nodes touching `range`, in document order.
    /// Later entries are more specific or equal; apply in order so later ones win.
    func highlight(_ range: NSRange) -> [(NSRange, String)] {
        guard let tree, let query else { return [] }
        ts_query_cursor_set_byte_range(cursor, UInt32(range.location * 2), UInt32(NSMaxRange(range) * 2))
        ts_query_cursor_exec(cursor, query.q, ts_tree_root_node(tree))
        var out: [(NSRange, String)] = []
        var m = TSQueryMatch(), idx: UInt32 = 0
        var lastId: UInt32 = .max, lastOk = true
        while ts_query_cursor_next_capture(cursor, &m, &idx) {
            if m.id != lastId {
                lastId = m.id
                lastOk = check(query.preds[Int(m.pattern_index)], m)
            }
            if !lastOk { ts_query_cursor_remove_match(cursor, m.id); continue }
            let c = m.captures[Int(idx)]
            let s = Int(ts_node_start_byte(c.node) / 2), e = Int(ts_node_end_byte(c.node) / 2)
            out.append((NSRange(location: s, length: e - s), query.names[Int(c.index)]))
        }
        return out
    }

    private func texts(_ a: Arg, _ m: TSQueryMatch) -> [String] {
        switch a {
        case .string(let s): return [s]
        case .capture(let id):
            return UnsafeBufferPointer(start: m.captures, count: Int(m.capture_count)).filter { $0.index == id }.map {
                let s = Int(ts_node_start_byte($0.node) / 2), e = Int(ts_node_end_byte($0.node) / 2)
                return reader.text.substring(with: NSRange(location: s, length: e - s))
            }
        }
    }

    private func check(_ preds: [Pred], _ m: TSQueryMatch) -> Bool {
        for p in preds {
            guard p.args.count >= 2 else { continue }
            let subj = texts(p.args[0], m)
            var ok: Bool
            switch p.op {
            case .eq:
                let other = texts(p.args[1], m)
                ok = subj.allSatisfy { s in other.allSatisfy { $0 == s } }
            case .match:
                guard let re = p.regex else { continue }
                ok = subj.allSatisfy { re.firstMatch(in: $0, range: NSRange(location: 0, length: ($0 as NSString).length)) != nil }
            case .anyOf:
                let set = p.args.dropFirst().compactMap { a -> String? in if case .string(let s) = a { return s } else { return nil } }
                ok = subj.allSatisfy { set.contains($0) }
            }
            if ok == p.negate { return false }
        }
        return true
    }
}

// MARK: self-test + bench (t5 wires these into selfTest / a flag)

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
    ]
    for (lang, src, want, old, new, wantAfter) in cases {
        precondition(Query.get(lang) != nil, "\(lang): query did not compile")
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
    print("treesitter selftest ok")
}

func treeSitterBench() {
    let unit = "export function f(a: number, b: string): Promise<void> { const x = [1, 2, 3].map((n) => n * 2); return g(\"s\" + b, x) }\n"
    var src = ""
    while src.utf16.count < 2_000_000 { src += unit }
    let t = src as NSString
    func ms(_ f: () -> Void) -> Double { let s = Date(); f(); return Date().timeIntervalSince(s) * 1000 }
    var d: TSDoc!
    _ = Query.get(.ts) // compile once, not part of the parse time
    let parse = ms { d = TSDoc(.ts, text: t) }
    let mid = t.length / 2
    let line = t.lineRange(for: NSRange(location: mid, length: 0))
    let vis = NSRange(location: line.location, length: unit.utf16.count * 100)
    var n = 0
    let hl = ms { n = d.highlight(vis).count }
    let hl2 = ms { n = d.highlight(vis).count }
    let t2 = t.replacingCharacters(in: NSRange(location: mid, length: 0), with: "x") as NSString
    let inc = ms { d.edit(range: NSRange(location: mid, length: 0), newLength: 1, text: t2) }
    print(String(format: "ts bench: %d bytes parse %.1f ms; highlight 100 lines (%d caps) %.2f ms (second run %.2f); 1-char incremental edit %.2f ms", t.length, parse, n, hl, hl2, inc))
}
