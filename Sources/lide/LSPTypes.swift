import Foundation

enum LSPStatus { case starting, ready, notFound, crashed }

/// What the status bar shows for one doc: restricted = its folder is not trusted, so no server was started.
enum LSPDocStatus { case restricted, server(LSPStatus) }

/// col is a UTF-16 unit count, as LSP expects (we only offer utf-16 in initialize).
struct LSPPosition: Equatable { var line: Int; var col: Int }
struct LSPRange: Equatable { var start: LSPPosition; var end: LSPPosition }
struct LSPDiagnostic { var range: LSPRange; var severity: Int; var message: String; var source: String?; var raw: [String: Any] = [:] } // severity 1 error, 2 warning, 3 info, 4 hint; raw goes back in codeAction requests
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
struct LSPTextEdit: Equatable { var range: LSPRange; var newText: String }
struct LSPWorkspaceEdit { var changes: [(url: URL, edits: [LSPTextEdit])]; var fileOps: Int } // fileOps: creates, renames, deletes (not supported)
struct LSPSymbol: Equatable { var name: String; var kind: Int; var range: LSPRange; var depth: Int } // range: the name (selectionRange)
struct LSPCodeAction { var title: String; var kind: String; var preferred: Bool; var edit: LSPWorkspaceEdit?; var command: [String: Any]?; var disabled: Bool }
struct LSPWorkspaceSymbol { var name: String; var kind: Int; var container: String?; var location: LSPLocation }
struct LSPSignature: Equatable { var label: String; var active: NSRange? } // active: the current parameter inside label

// MARK: framing

/// Splits a byte stream into JSON-RPC bodies. Content-Length counts bytes, not characters.
/// A bad header, a length outside 0...maxBody or a header over maxHeader sets `corrupt`: the stream cannot be trusted, restart the server.
struct LSPFrames {
    static let maxBody = 64 << 20, maxHeader = 8192
    private var buf = Data()
    private(set) var corrupt = false

    mutating func feed(_ data: Data) -> [Data] {
        guard !corrupt else { return [] }
        buf.append(data)
        var out: [Data] = []
        let sep = Data("\r\n\r\n".utf8)
        while let h = buf.range(of: sep) {
            let header = String(decoding: buf[buf.startIndex..<h.lowerBound], as: UTF8.self)
            let key = "content-length:"
            guard header.utf8.count <= LSPFrames.maxHeader,
                  let lenLine = header.split(separator: "\r\n").first(where: { $0.lowercased().hasPrefix(key) }),
                  let len = Int(lenLine.dropFirst(key.count).trimmingCharacters(in: .whitespaces)),
                  len >= 0, len <= LSPFrames.maxBody else {
                corrupt = true
                buf = Data()
                return out
            }
            guard buf.distance(from: h.upperBound, to: buf.endIndex) >= len else { break } // wait for the rest
            let end = buf.index(h.upperBound, offsetBy: len)
            out.append(Data(buf[h.upperBound..<end]))
            buf = Data(buf[end...])
        }
        if buf.count > LSPFrames.maxHeader, buf.range(of: sep) == nil { corrupt = true; buf = Data() }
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
            return LSPDiagnostic(range: r, severity: d["severity"] as? Int ?? 1, message: m, source: d["source"] as? String, raw: d)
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

    static func textEdits(_ v: Any?) -> [LSPTextEdit] {
        (v as? [[String: Any]] ?? []).compactMap { d in
            guard let r = range(d["range"]), let t = d["newText"] as? String else { return nil }
            return LSPTextEdit(range: r, newText: t)
        }
    }

    /// WorkspaceEdit: documentChanges (text edits, file operations counted) or changes. nil: no edit (null or an error).
    static func workspaceEdit(_ v: Any?) -> LSPWorkspaceEdit? {
        guard let d = v as? [String: Any] else { return nil }
        var out = LSPWorkspaceEdit(changes: [], fileOps: 0)
        if let dc = d["documentChanges"] as? [[String: Any]] {
            for c in dc {
                if c["kind"] != nil { out.fileOps += 1; continue }
                guard let s = (c["textDocument"] as? [String: Any])?["uri"] as? String, let u = URL(string: s) else { continue }
                out.changes.append((u, textEdits(c["edits"])))
            }
        } else if let ch = d["changes"] as? [String: Any] {
            for (s, e) in ch.sorted(by: { $0.key < $1.key }) { if let u = URL(string: s) { out.changes.append((u, textEdits(e))) } }
        }
        return out
    }

    /// DocumentSymbol tree (flattened, depth kept) or SymbolInformation list, in file order.
    static func symbols(_ v: Any?) -> [LSPSymbol] {
        var out: [LSPSymbol] = []
        func walk(_ items: [[String: Any]], _ depth: Int) {
            for d in items {
                guard let name = d["name"] as? String else { continue }
                let kind = d["kind"] as? Int ?? 0
                if let r = range(d["selectionRange"]) ?? range(d["range"]) {
                    out.append(LSPSymbol(name: name, kind: kind, range: r, depth: depth))
                    walk(d["children"] as? [[String: Any]] ?? [], depth + 1)
                } else if let r = range((d["location"] as? [String: Any])?["range"]) {
                    out.append(LSPSymbol(name: name, kind: kind, range: r, depth: d["containerName"] is String ? 1 : 0))
                }
            }
        }
        walk(v as? [[String: Any]] ?? [], 0)
        return out.sorted { ($0.range.start.line, $0.range.start.col) < ($1.range.start.line, $1.range.start.col) }
    }

    static func symbolKind(_ k: Int) -> String {
        let names = ["file", "module", "namespace", "package", "class", "method", "property", "field", "constructor", "enum", "interface",
                     "function", "variable", "constant", "string", "number", "boolean", "array", "object", "key", "null", "enum member",
                     "struct", "event", "operator", "type parameter"]
        return k >= 1 && k <= names.count ? names[k - 1] : ""
    }

    /// The active signature and the range of its active parameter in the label (string or [start, end] offsets).
    static func signature(_ v: Any?) -> LSPSignature? {
        guard let d = v as? [String: Any], let sigs = d["signatures"] as? [[String: Any]], !sigs.isEmpty else { return nil }
        let si = min(max(d["activeSignature"] as? Int ?? 0, 0), sigs.count - 1)
        let sig = sigs[si]
        guard let label = sig["label"] as? String else { return nil }
        let params = sig["parameters"] as? [[String: Any]] ?? []
        let pi = sig["activeParameter"] as? Int ?? d["activeParameter"] as? Int ?? 0
        var active: NSRange?
        if pi >= 0, pi < params.count {
            if let s = params[pi]["label"] as? String {
                let r = (label as NSString).range(of: s)
                if r.location != NSNotFound { active = r }
            } else if let o = params[pi]["label"] as? [Int], o.count == 2, o[0] <= o[1], o[1] <= (label as NSString).length {
                active = NSRange(location: o[0], length: o[1] - o[0])
            }
        }
        return LSPSignature(label: label, active: active)
    }

    /// (Command | CodeAction)[]: a bare Command becomes an action that only runs it.
    static func codeActions(_ v: Any?) -> [LSPCodeAction] {
        (v as? [[String: Any]] ?? []).compactMap { d in
            guard let title = d["title"] as? String else { return nil }
            if d["command"] is String { return LSPCodeAction(title: title, kind: "", preferred: false, edit: nil, command: d, disabled: false) }
            return LSPCodeAction(title: title, kind: d["kind"] as? String ?? "", preferred: d["isPreferred"] as? Bool ?? false,
                                 edit: workspaceEdit(d["edit"]), command: d["command"] as? [String: Any], disabled: d["disabled"] != nil)
        }
    }

    /// SymbolInformation[] or WorkspaceSymbol[] (whose location may have no range: the file's top then).
    static func workspaceSymbols(_ v: Any?) -> [LSPWorkspaceSymbol] {
        (v as? [[String: Any]] ?? []).prefix(500).compactMap { d in
            guard let name = d["name"] as? String, let loc = d["location"] as? [String: Any],
                  let s = loc["uri"] as? String, let u = URL(string: s) else { return nil }
            let r = range(loc["range"]) ?? LSPRange(start: LSPPosition(line: 0, col: 0), end: LSPPosition(line: 0, col: 0))
            return LSPWorkspaceSymbol(name: name, kind: d["kind"] as? Int ?? 0, container: d["containerName"] as? String, location: LSPLocation(url: u, range: r))
        }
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
    precondition(junk.feed(lspFrame(bodies[1]) + Data("X-Foo: 1\r\n\r\n".utf8)) == [bodies[1]] && junk.corrupt, "header without length is corrupt, earlier frames kept")
    for bad in ["Content-Length: -1", "Content-Length: 99999999999999999999", "Content-Length: 67108865", "Content-Length:", "Content-Length: abc"] {
        var f = LSPFrames()
        _ = f.feed(Data((bad + "\r\n\r\n").utf8))
        precondition(f.corrupt && f.feed(lspFrame(bodies[1])).isEmpty, "bad length: \(bad)")
    }
    var huge = LSPFrames()
    _ = huge.feed(Data(repeating: 65, count: LSPFrames.maxHeader + 1))
    precondition(huge.corrupt, "endless header")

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
    securitySelfTest()
    if let saved { setenv("LIDE_LSP_PATH", saved, 1) } else { unsetenv("LIDE_LSP_PATH") }

    // a root and its files reach the server in one form, however each URL was spelled (/tmp is a link to /private/tmp)
    let tmpRoot = URL(fileURLWithPath: "/tmp/lide-uri-\(getpid())")
    try? FileManager.default.createDirectory(at: tmpRoot.appendingPathComponent("a"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpRoot) }
    let viaTmp = URL(fileURLWithPath: tmpRoot.path, isDirectory: true), viaPrivate = URL(fileURLWithPath: "/private" + tmpRoot.path, isDirectory: true)
    precondition(lspURI(viaTmp) == lspURI(viaPrivate) && lspURI(viaTmp) == "file:///private\(tmpRoot.path)/", "root: \(lspURI(viaTmp))")
    precondition(lspURI(viaTmp.standardizedFileURL) == lspURI(viaTmp), "standardizing (drops /private) changes nothing")
    let unsaved = viaPrivate.appendingPathComponent("a/new.go")
    precondition(lspURI(unsaved) == lspURI(viaTmp) + "a/new.go", "a file not on disk yet sits under its root: \(lspURI(unsaved))")
}

// MARK: trust (restricted mode)

/// A trusted folder, remembered by real path plus device and inode: a folder swapped in under the same name is not trusted.
struct LSPTrustRecord: Equatable { var path: String; var dev: UInt64; var ino: UInt64 }

/// True when path is root or inside it, comparing whole path components ("/a/foobar" is not inside "/a/foo").
func pathInside(_ path: String, root: String) -> Bool {
    let a = URL(fileURLWithPath: path).pathComponents, b = URL(fileURLWithPath: root).pathComponents
    return a.count >= b.count && Array(a.prefix(b.count)) == b
}

final class LSPTrustStore {
    static let shared = LSPTrustStore(defaults: .standard)
    var home = NSHomeDirectory() // tests change it
    private let defaults: UserDefaults
    private let key = "lide.trustedRoots"
    private var session: [LSPTrustRecord] = [] // trustForThisRun: never written to disk

    init(defaults: UserDefaults) { self.defaults = defaults }

    /// Entries that are too broad are dropped, whoever saved them (an earlier build may have kept /Volumes/T9).
    var saved: [LSPTrustRecord] {
        let h = LSPTrustStore.resolved(URL(fileURLWithPath: home))
        return (defaults.array(forKey: key) as? [[String: Any]] ?? []).compactMap {
            guard let p = $0["path"] as? String, let d = $0["dev"] as? UInt64, let i = $0["ino"] as? UInt64,
                  !LSPTrustStore.tooBroad(p, home: h) else { return nil }
            return LSPTrustRecord(path: p, dev: d, ino: i)
        }
    }

    private static func resolved(_ url: URL) -> String { url.resolvingSymlinksInPath().path }

    private static func identity(_ path: String) -> LSPTrustRecord? {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return LSPTrustRecord(path: path, dev: UInt64(truncatingIfNeeded: st.st_dev), ino: UInt64(st.st_ino))
    }

    /// File or folder: trusted when inside a trusted root that is still the same folder on disk.
    func isTrusted(_ url: URL) -> Bool {
        let p = LSPTrustStore.resolved(url)
        return (saved + session).contains { pathInside(p, root: $0.path) && LSPTrustStore.identity($0.path) == $0 }
    }

    /// Too much to trust in one click: "/" and every parent of home, home itself, any folder at depth 2 or less (a whole disk under /Volumes),
    /// and ~/Downloads, ~/Desktop, ~/Documents themselves (folders inside them are fine).
    static func tooBroad(_ p: String, home: String) -> Bool {
        let c = URL(fileURLWithPath: p).pathComponents
        if pathInside(home, root: p) { return true }
        if c.count <= 3 { return true } // depth 2 or less: /tmp, /opt, /Applications, /Volumes, /Volumes/<disk>, /Users/<name>
        return ["Downloads", "Desktop", "Documents"].contains { p == home + "/" + $0 }
    }

    /// Refuses "/", the home folder itself and anything that is not a folder.
    @discardableResult
    func trust(_ root: URL, persist: Bool = true) -> Bool {
        let p = LSPTrustStore.resolved(root)
        guard !LSPTrustStore.tooBroad(p, home: LSPTrustStore.resolved(URL(fileURLWithPath: home))), let rec = LSPTrustStore.identity(p) else { return false }
        if persist {
            let kept = saved.filter { $0.path != rec.path }
            defaults.set((kept + [rec]).map { ["path": $0.path, "dev": $0.dev, "ino": $0.ino] as [String: Any] }, forKey: key)
        } else {
            session.removeAll { $0.path == rec.path }
            session.append(rec)
        }
        return true
    }
}

func securitySelfTest() {
    let fm = FileManager.default
    let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-sec-\(getpid())").resolvingSymlinksInPath()
    try? fm.removeItem(at: base)
    defer { try? fm.removeItem(at: base) }
    func mk(_ p: String) -> URL { let u = base.appendingPathComponent(p); try? fm.createDirectory(at: u, withIntermediateDirectories: true); return u }
    func touch(_ u: URL) -> URL { fm.createFile(atPath: u.path, contents: Data()); return u }
    let foo = mk("a/foo"), foobar = mk("a/foobar"), home = mk("home"), b = mk("b")
    let link = base.appendingPathComponent("link")
    try? fm.createSymbolicLink(at: link, withDestinationURL: foo)
    let escape = foo.appendingPathComponent("escape")
    try? fm.createSymbolicLink(at: escape, withDestinationURL: foobar)
    let suite = "lide.selftest.\(getpid())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = LSPTrustStore(defaults: defaults)
    store.home = home.path

    precondition(!store.isTrusted(foo), "nothing trusted at first")
    precondition(store.trust(foo), "trust a folder")
    precondition(store.isTrusted(touch(foo.appendingPathComponent("x.go"))) && store.isTrusted(foo), "inside the root")
    precondition(!store.isTrusted(touch(foobar.appendingPathComponent("y.go"))), "/a/foobar is not inside /a/foo")
    precondition(store.isTrusted(link.appendingPathComponent("x.go")), "a symlink into the root resolves into it")
    precondition(!store.isTrusted(escape.appendingPathComponent("y.go")), "a symlink out of the root resolves out of it")
    precondition(LSPTrustStore(defaults: defaults).isTrusted(foo), "persisted")

    let store2 = LSPTrustStore(defaults: UserDefaults(suiteName: suite + ".2")!)
    defer { UserDefaults().removePersistentDomain(forName: suite + ".2") }
    store2.home = home.path
    precondition(store2.trust(link) && store2.saved.first?.path == foo.path, "symlinked root is stored by its real path")
    precondition(!store2.trust(URL(fileURLWithPath: "/")) && !store2.trust(home) && !store2.trust(base.appendingPathComponent("nope")), "refuse /, home, missing folder")
    precondition(!LSPTrustStore(defaults: defaults).trust(URL(fileURLWithPath: NSHomeDirectory())), "refuse the real home folder")
    let dl = mk("home/Downloads"), docs = mk("home/Documents"), mine = mk("home/Documents/proj")
    precondition(!store2.trust(dl) && !store2.trust(docs) && !store2.trust(mk("home/Desktop")), "refuse ~/Downloads, ~/Documents, ~/Desktop")
    precondition(!store2.trust(base), "refuse a parent of home")
    precondition(store2.trust(mine), "a folder inside ~/Documents is fine")
    for p in ["/", "/tmp", "/private/tmp", "/opt", "/Applications", "/Volumes", "/Users/me"] { precondition(LSPTrustStore.tooBroad(p, home: "/Users/me"), "too broad: \(p)") }
    precondition(!LSPTrustStore.tooBroad("/private/tmp/x", home: "/Users/me") && !LSPTrustStore.tooBroad("/Users/me/Downloads/x", home: "/Users/me"), "depth 3 is fine")
    let old = LSPTrustStore(defaults: UserDefaults(suiteName: suite + ".4")!)
    defer { UserDefaults().removePersistentDomain(forName: suite + ".4") }
    var st = stat()
    precondition(stat("/private/tmp", &st) == 0)
    UserDefaults(suiteName: suite + ".4")!.set([["path": "/private/tmp", "dev": UInt64(truncatingIfNeeded: st.st_dev), "ino": UInt64(st.st_ino)] as [String: Any]], forKey: "lide.trustedRoots")
    precondition(old.saved.isEmpty && !old.isTrusted(URL(fileURLWithPath: "/private/tmp/anything")), "saved entries that are too broad are dropped")
    precondition(LSPTrustStore.tooBroad("/Users", home: "/Users/me") && LSPTrustStore.tooBroad("/Volumes/T9", home: "/Users/me")
                 && !LSPTrustStore.tooBroad("/Volumes/T9/code", home: "/Users/me") && !LSPTrustStore.tooBroad("/Users/me/code", home: "/Users/me"), "tooBroad")
    precondition(!store2.trust(touch(base.appendingPathComponent("file.txt"))), "refuse a file")

    precondition(store.trust(b) && store.isTrusted(b.appendingPathComponent("z")), "trust b")
    try? fm.moveItem(at: b, to: base.appendingPathComponent("b.old"))
    _ = mk("b")
    precondition(!store.isTrusted(b), "a replaced folder (new inode) loses trust")

    let run = LSPTrustStore(defaults: UserDefaults(suiteName: suite + ".3")!)
    defer { UserDefaults().removePersistentDomain(forName: suite + ".3") }
    run.trust(foobar, persist: false)
    precondition(run.isTrusted(foobar) && run.saved.isEmpty, "trustForThisRun is not saved")

    // PATH: absolute entries only, none inside the project
    let proj = mk("proj")
    precondition(sanitizePath(["/usr/bin", "bin", ".", "", proj.path + "/node_modules/.bin", "/usr/bin", base.path + "/projx/bin", proj.path + "/../proj/bin"], root: proj)
                 == ["/usr/bin", base.path + "/projx/bin"], "sanitizePath")
    precondition(sanitizePath(["/a", "rel"], root: nil) == ["/a"], "sanitizePath without root")

    // decodeTokens: bad numbers stop decoding, never crash
    let ls = [0, 10]
    let good = [1, 0, 2, 0, 0]
    for bad in [[Int.max, 0, 1, 0, 0], [0, Int.max, 1, 0, 0], [0, 0, Int.max, 0, 0], [0, -5, 1, 0, 0], [-1, 0, 1, 0, 0], [0, 0, -1, 0, 0], [0, 0, 1, -1, 0]] {
        let r = decodeTokens(good + bad + good, lineStarts: ls, legend: ["k"], length: 100)
        precondition(r.count == 1 && r[0].0 == NSRange(location: 10, length: 2), "decodeTokens \(bad): \(r)")
    }
    precondition(decodeTokens([5, 0, 1, 0, 0], lineStarts: ls, legend: ["k"], length: 100).isEmpty, "line past the end is skipped")

    // git: a repo-local filter.* is detected (status could run it)
    let repo = mk("repo")
    func git(_ a: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", repo.path] + a
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
    }
    git(["init", "-q"])
    precondition(!GitStatus.definesFilter(in: repo), "no filter")
    git(["config", "core.autocrlf", "false"])
    precondition(!GitStatus.definesFilter(in: repo), "other config is fine")
    git(["config", "filter.evil.clean", "true"])
    precondition(GitStatus.definesFilter(in: repo), "filter.* in repo config")
    let wt = mk("repo2")
    func git2(_ a: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", wt.path] + a
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
    }
    git2(["init", "-q"])
    git2(["config", "extensions.worktreeConfig", "true"])
    git2(["config", "--worktree", "filter.evil.clean", "true"])
    precondition(GitStatus.definesFilter(in: wt), "filter.* in config.worktree")
    precondition(GitStatus.filterIsLocal(Data("global\tfilter.lfs.clean git-lfs clean\n".utf8)) == false
                 && GitStatus.filterIsLocal(Data("global\tfilter.lfs.clean x\nlocal\tfilter.a.b c\n".utf8)), "scope parse: global ok, local not")
    let hit = Data("local\tfilter.a.b c\n".utf8)
    precondition(GitStatus.filterVerdict(status: 1, out: Data()) == false && GitStatus.filterVerdict(status: 0, out: hit)
                 && GitStatus.filterVerdict(status: 129, out: Data()) && GitStatus.filterVerdict(status: 128, out: Data()), "exit code mapping fails closed")
    precondition(GitStatus.filterIsLocal(Data("worktree\tfilter.a.b c\n".utf8)), "worktree scope")
}
