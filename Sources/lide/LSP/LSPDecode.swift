import Foundation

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

    /// DocumentHighlight[] | null: just the ranges (read and write look the same here).
    static func highlights(_ v: Any?) -> [LSPRange] { (v as? [[String: Any]] ?? []).compactMap { range($0["range"]) } }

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
