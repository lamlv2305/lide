import Foundation

enum LSPStatus { case starting, ready, notFound, crashed }

/// col is a UTF-16 unit count, as LSP expects (we only offer utf-16 in initialize).
struct LSPPosition: Equatable { var line: Int; var col: Int }
struct LSPRange: Equatable { var start: LSPPosition; var end: LSPPosition }
struct LSPDiagnostic { var range: LSPRange; var severity: Int; var message: String; var source: String? } // severity 1 error, 2 warning, 3 info, 4 hint
struct LSPLocation { var url: URL; var range: LSPRange }
struct LSPCompletionItem {
    var label: String
    var kind: Int
    var detail: String?
    var insertText: String
    var edit: (range: LSPRange, newText: String)?
    var sortText: String
}
struct LSPCompletionList { var items: [LSPCompletionItem]; var isIncomplete: Bool }

// MARK: framing

/// Splits a byte stream into JSON-RPC bodies. Content-Length counts bytes, not characters.
struct LSPFrames {
    private var buf = Data()

    mutating func feed(_ data: Data) -> [Data] {
        buf.append(data)
        var out: [Data] = []
        let sep = Data("\r\n\r\n".utf8)
        while let h = buf.range(of: sep) {
            let header = String(decoding: buf[buf.startIndex..<h.lowerBound], as: UTF8.self)
            guard let lenLine = header.split(separator: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }),
                  let len = Int(lenLine.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) else {
                buf.removeSubrange(buf.startIndex..<h.upperBound)
                continue
            }
            guard buf.distance(from: h.upperBound, to: buf.endIndex) >= len else { break } // wait for the rest
            let end = buf.index(h.upperBound, offsetBy: len)
            out.append(Data(buf[h.upperBound..<end]))
            buf = Data(buf[end...])
        }
        return out
    }
}

func lspFrame(_ body: Data) -> Data { Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body }

// MARK: text mirror

func lspNewlines(_ s: NSString) -> [Int] {
    var out: [Int] = []
    var buf = [unichar](repeating: 0, count: 4096)
    var i = 0
    let n = s.length
    while i < n {
        let c = min(4096, n - i)
        s.getCharacters(&buf, range: NSRange(location: i, length: c))
        for k in 0..<c where buf[k] == 10 { out.append(i + k) }
        i += c
    }
    return out
}

/// Cheap fingerprint (FNV-1a over UTF-16 units) used to compare our shadow with the real text.
func lspHash(_ s: NSString) -> UInt64 {
    var h: UInt64 = 0xcbf29ce484222325
    var buf = [unichar](repeating: 0, count: 4096)
    var i = 0
    let n = s.length
    while i < n {
        let c = min(4096, n - i)
        s.getCharacters(&buf, range: NSRange(location: i, length: c))
        for k in 0..<c { h = (h ^ UInt64(buf[k])) &* 0x100000001b3 }
        i += c
    }
    return h
}

/// Line start offsets (UTF-16). ponytail: only \n ends a line; a lone \r is a normal character.
struct LSPLineIndex {
    private(set) var starts: [Int] = [0]

    init(_ s: NSString) { starts = [0] + lspNewlines(s).map { $0 + 1 } }

    func line(of off: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= off { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func position(_ off: Int) -> LSPPosition {
        let l = line(of: off)
        return LSPPosition(line: l, col: off - starts[l])
    }

    /// Offset for a position, clamped to the end of its line.
    func offset(_ p: LSPPosition, length: Int) -> Int {
        guard p.line >= 0, p.line < starts.count else { return length }
        let lineEnd = p.line + 1 < starts.count ? starts[p.line + 1] - 1 : length
        return min(starts[p.line] + max(0, p.col), lineEnd)
    }

    private func upper(_ x: Int) -> Int { // first index with starts[i] > x
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] > x { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    mutating func replace(_ r: NSRange, with new: NSString) {
        let lo = upper(r.location), hi = upper(NSMaxRange(r))
        let delta = new.length - r.length
        let ins = lspNewlines(new).map { r.location + $0 + 1 }
        if delta != 0 { for i in hi..<starts.count { starts[i] += delta } }
        starts.replaceSubrange(lo..<hi, with: ins)
    }
}

/// What the server believes a document contains. Touched only on the client's write queue.
final class LSPShadow {
    let text: NSMutableString
    var index: LSPLineIndex
    var version: Int

    init(_ s: NSString, version: Int) {
        text = NSMutableString(string: s as String)
        index = LSPLineIndex(s)
        self.version = version
    }

    func reset(_ s: NSString) {
        text.setString(s as String)
        index = LSPLineIndex(s)
    }

    /// Apply an edit described after the fact: editedRange is in the new text. Returns the replaced range in the old text, or nil if the numbers do not fit.
    func applyEdit(edited: NSRange, delta: Int, text new: String) -> LSPRange? {
        let n = new as NSString
        let pre = NSRange(location: edited.location, length: edited.length - delta)
        guard pre.location >= 0, pre.length >= 0, NSMaxRange(pre) <= text.length, n.length == edited.length else { return nil }
        let range = LSPRange(start: index.position(pre.location), end: index.position(NSMaxRange(pre)))
        text.replaceCharacters(in: pre, with: new)
        index.replace(pre, with: n)
        return range
    }
}

// MARK: decoding (runs on the reader thread)

enum LSPDecode {
    static func position(_ v: Any?) -> LSPPosition? {
        guard let d = v as? [String: Any], let l = d["line"] as? Int, let c = d["character"] as? Int else { return nil }
        return LSPPosition(line: l, col: c)
    }

    static func range(_ v: Any?) -> LSPRange? {
        guard let d = v as? [String: Any], let s = position(d["start"]), let e = position(d["end"]) else { return nil }
        return LSPRange(start: s, end: e)
    }

    static func diagnostics(_ params: Any?) -> (URL, [LSPDiagnostic])? {
        guard let p = params as? [String: Any], let s = p["uri"] as? String, let url = URL(string: s) else { return nil }
        let list = (p["diagnostics"] as? [[String: Any]] ?? []).compactMap { d -> LSPDiagnostic? in
            guard let r = range(d["range"]), let m = d["message"] as? String else { return nil }
            return LSPDiagnostic(range: r, severity: d["severity"] as? Int ?? 1, message: m, source: d["source"] as? String)
        }
        return (url, list)
    }

    /// Location | Location[] | LocationLink[] | null
    static func locations(_ v: Any?) -> [LSPLocation] {
        let items: [[String: Any]] = (v as? [[String: Any]]) ?? (v as? [String: Any]).map { [$0] } ?? []
        return items.compactMap { d in
            if let s = d["uri"] as? String, let u = URL(string: s), let r = range(d["range"]) { return LSPLocation(url: u, range: r) }
            if let s = d["targetUri"] as? String, let u = URL(string: s), let r = range(d["targetSelectionRange"] ?? d["targetRange"]) { return LSPLocation(url: u, range: r) }
            return nil
        }
    }

    /// string | MarkedString | MarkupContent | array of those
    static func markup(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let d = v as? [String: Any] { return d["value"] as? String }
        if let a = v as? [Any] {
            let parts = a.compactMap(markup).filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
        }
        return nil
    }

    static func hover(_ v: Any?) -> String? {
        guard let s = markup((v as? [String: Any])?["contents"]), !s.isEmpty else { return nil }
        return s
    }

    static let maxCompletions = 200

    static func completion(_ v: Any?) -> LSPCompletionList {
        let obj = v as? [String: Any]
        let raw = (v as? [[String: Any]]) ?? (obj?["items"] as? [[String: Any]]) ?? []
        var items = raw.compactMap { d -> LSPCompletionItem? in
            guard let label = d["label"] as? String else { return nil }
            var edit: (range: LSPRange, newText: String)?
            if let te = d["textEdit"] as? [String: Any], let text = te["newText"] as? String,
               let r = range(te["range"] ?? te["insert"]) { edit = (r, text) }
            return LSPCompletionItem(label: label, kind: d["kind"] as? Int ?? 0, detail: d["detail"] as? String,
                                     insertText: edit?.newText ?? d["insertText"] as? String ?? label, edit: edit,
                                     sortText: d["sortText"] as? String ?? label)
        }
        items.sort { $0.sortText < $1.sortText }
        return LSPCompletionList(items: Array(items.prefix(maxCompletions)), isIncomplete: obj?["isIncomplete"] as? Bool ?? false)
    }
}

// MARK: self test

func lspSelfTest() {
    // framing: every split point, multibyte body, byte by byte
    let bodies = ["{\"a\":\"h\u{e9}llo \u{65e5}\u{672c} \u{1F600}\"}", "{\"b\":1}"].map { Data($0.utf8) }
    let wire = bodies.map(lspFrame).reduce(Data(), +)
    precondition(String(decoding: bodies[0], as: UTF8.self).count < bodies[0].count, "body has multibyte characters")
    var all = LSPFrames()
    precondition(all.feed(wire) == bodies, "merged messages")
    for cut in 0...wire.count {
        var f = LSPFrames()
        let got = f.feed(wire.prefix(cut)) + f.feed(wire.suffix(from: cut))
        precondition(got == bodies, "split at \(cut)")
    }
    var one = LSPFrames()
    var bytes: [Data] = []
    for b in wire { bytes += one.feed(Data([b])) }
    precondition(bytes == bodies, "byte by byte")
    var junk = LSPFrames()
    precondition(junk.feed(Data("X-Foo: 1\r\n\r\n".utf8) + lspFrame(bodies[1])) == [bodies[1]], "header without length is skipped")

    // UTF-16 positions
    let t = "a\u{1F600}b\n\u{3bb}\n\nend" as NSString
    let idx = LSPLineIndex(t)
    precondition(idx.starts == [0, 5, 7, 8], "line starts \(idx.starts)")
    precondition(idx.position(3) == LSPPosition(line: 0, col: 3), "after emoji is col 3")
    precondition(idx.position(6) == LSPPosition(line: 1, col: 1))
    precondition(idx.position(t.length) == LSPPosition(line: 3, col: 3))
    for o in 0...t.length { precondition(idx.offset(idx.position(o), length: t.length) == o, "roundtrip \(o)") }
    precondition(idx.offset(LSPPosition(line: 0, col: 99), length: t.length) == 4, "col clamps to line end")
    precondition(idx.offset(LSPPosition(line: 9, col: 0), length: t.length) == t.length, "line clamps to end")

    // shadow vs real text under random edits
    var seed: UInt64 = 42
    func rnd(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(max(n, 1))) }
    let pieces = ["a", "bc", "\n", "\n\n", "\u{1F600}", "\u{e9}", " ", "x\ny\nz"]
    let real = NSMutableString(string: "start\nline two\n")
    let shadow = LSPShadow(real, version: 1)
    for step in 0..<3000 {
        let loc = rnd(real.length + 1)
        let len = rnd(min(real.length - loc, 12) + 1)
        var new = ""
        for _ in 0..<rnd(5) { new += pieces[rnd(pieces.count)] }
        let wantRange = LSPRange(start: LSPLineIndex(real).position(loc), end: LSPLineIndex(real).position(loc + len))
        real.replaceCharacters(in: NSRange(location: loc, length: len), with: new)
        let n = new as NSString
        let r = shadow.applyEdit(edited: NSRange(location: loc, length: n.length), delta: n.length - len, text: new)
        precondition(r == wantRange, "edit range at step \(step)")
        precondition(shadow.text.isEqual(to: real as String), "shadow text at step \(step)")
        precondition(shadow.index.starts == LSPLineIndex(real).starts, "shadow lines at step \(step)")
    }
    precondition(lspHash(shadow.text) == lspHash(real) && lspHash("a") != lspHash("b"), "hash")
    precondition(shadow.applyEdit(edited: NSRange(location: 0, length: 5), delta: 0, text: "abc") == nil, "bad numbers rejected")

    // decoding
    let loc: [String: Any] = ["targetUri": "file:///x.go", "targetRange": ["start": ["line": 1, "character": 2], "end": ["line": 1, "character": 5]]]
    precondition(LSPDecode.locations([loc]).first?.range.start == LSPPosition(line: 1, col: 2), "LocationLink")
    precondition(LSPDecode.hover(["contents": [["language": "go", "value": "func f()"], "doc"]]) == "func f()\n\ndoc", "hover array")
    precondition(LSPDecode.hover(["contents": ["kind": "markdown", "value": "hi"]]) == "hi" && LSPDecode.hover(NSNull()) == nil, "hover markup/null")
    let items = (0..<500).map { ["label": "i\($0)", "sortText": String(format: "%04d", 500 - $0)] as [String: Any] }
    let list = LSPDecode.completion(["isIncomplete": true, "items": items])
    precondition(list.items.count == LSPDecode.maxCompletions && list.isIncomplete && list.items[0].label == "i499", "completion limit and sort")

    let saved = getenv("LIDE_LSP_PATH").map { String(cString: $0) }
    setenv("LIDE_LSP_PATH", "/a:/b", 1)
    precondition(shellPath() == ["/a", "/b"], "LIDE_LSP_PATH overrides the search path")
    if let saved { setenv("LIDE_LSP_PATH", saved, 1) } else { unsetenv("LIDE_LSP_PATH") }
}
