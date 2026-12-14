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
