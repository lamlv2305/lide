import AppKit

// MARK: self test

func lspFeaturesSelfTest() {
    func pos(_ l: Int, _ c: Int) -> [String: Int] { ["line": l, "character": c] }
    func rng(_ l0: Int, _ c0: Int, _ l1: Int, _ c1: Int) -> [String: Any] { ["start": pos(l0, c0), "end": pos(l1, c1)] }
    let r = LSPRange(start: LSPPosition(line: 0, col: 0), end: LSPPosition(line: 0, col: 1))

    // workspace edits: changes, documentChanges, file operations counted
    let ch = LSPDecode.workspaceEdit(["changes": ["file:///b.go": [["range": rng(0, 0, 0, 1), "newText": "x"]], "file:///a.go": []]])!
    precondition(ch.changes.map(\.url.path) == ["/a.go", "/b.go"] && ch.changes[1].edits == [LSPTextEdit(range: r, newText: "x")] && ch.fileOps == 0, "changes form")
    let dc = LSPDecode.workspaceEdit(["documentChanges": [["textDocument": ["uri": "file:///a.go", "version": 3], "edits": [["range": rng(0, 0, 0, 1), "newText": "y"]]],
                                                          ["kind": "rename", "oldUri": "file:///a.go", "newUri": "file:///c.go"]]])!
    precondition(dc.changes.count == 1 && dc.changes[0].edits[0].newText == "y" && dc.fileOps == 1, "documentChanges form, rename op counted")
    precondition(LSPDecode.workspaceEdit(nil) == nil, "null edit")

    // symbols: tree flattened in file order with depth; flat SymbolInformation
    let tree: [[String: Any]] = [["name": "T", "kind": 23, "range": rng(0, 0, 9, 1), "selectionRange": rng(0, 5, 0, 6),
                                  "children": [["name": "m", "kind": 6, "range": rng(2, 0, 3, 1), "selectionRange": rng(2, 7, 2, 8)]]],
                                 ["name": "f", "kind": 12, "range": rng(11, 0, 12, 1), "selectionRange": rng(11, 5, 11, 6)]]
    precondition(LSPDecode.symbols(tree).map { "\($0.name)\($0.depth)" } == ["T0", "m1", "f0"] && LSPDecode.symbols(tree)[0].range.start.col == 5, "symbol tree")
    let flat: [[String: Any]] = [["name": "b", "kind": 12, "location": ["uri": "file:///a", "range": rng(4, 0, 4, 1)]],
                                 ["name": "a", "kind": 6, "containerName": "T", "location": ["uri": "file:///a", "range": rng(1, 0, 1, 1)]]]
    precondition(LSPDecode.symbols(flat).map { "\($0.name)\($0.depth)" } == ["a1", "b0"], "flat symbols sorted by line")
    let f12 = NSMenuItem(title: "", action: nil, keyEquivalent: String(UnicodeScalar(NSF12FunctionKey)!)), up = NSMenuItem(title: "", action: nil, keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!))
    f12.keyEquivalentModifierMask = .shift; up.keyEquivalentModifierMask = .option
    precondition(f12.keyHint == "⇧F12" && up.keyHint == "⌥↑", "key hints: \(f12.keyHint) \(up.keyHint)")
    precondition(LSPDecode.symbolKind(12) == "function" && LSPDecode.symbolKind(23) == "struct" && LSPDecode.symbolKind(99) == "", "kind names")

    // signature help: parameter by string or by offsets
    let sig: [String: Any] = ["signatures": [["label": "f(a int, b string)", "parameters": [["label": "a int"], ["label": [9, 17]]]]], "activeParameter": 1]
    precondition(LSPDecode.signature(sig) == LSPSignature(label: "f(a int, b string)", active: NSRange(location: 9, length: 8)), "offset label")
    var s1 = sig; s1["activeParameter"] = 0
    precondition(LSPDecode.signature(s1)?.active == NSRange(location: 2, length: 5), "string label")
    precondition(LSPDecode.signature(["signatures": []]) == nil && LSPDecode.signature(nil) == nil, "no signature")

    // markdown headings, not inside code fences
    let md = "# A\ntext\n## B\n```\n# not\n```\n### C\n#nospace\n" as NSString
    precondition(markdownHeadings(md).map { "\($0.name)\($0.depth)@\($0.range.start.line)" } == ["A0@0", "B1@2", "C2@6"], "headings: \(markdownHeadings(md).map(\.name))")

    // edits from a server: one undo step, same-position inserts keep their order, the caret follows
    let wasActive = Bench.active
    Bench.active = true
    defer { Bench.active = wasActive }
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-lspfeat-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let u = dir.appendingPathComponent("a.go")
    try? "package a\nfunc  f( ) {}\nvar x = f\n".write(to: u, atomically: true, encoding: .utf8)
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    area.open(u)
    let d = area.current!
    func lr(_ l0: Int, _ c0: Int, _ l1: Int, _ c1: Int) -> LSPRange { LSPRange(start: LSPPosition(line: l0, col: c0), end: LSPPosition(line: l1, col: c1)) }
    d.textView.setSelectedRange(NSRange(location: 32, length: 0)) // on "f" in "var x = f"
    area.applyLSPEdits(d, [LSPTextEdit(range: lr(1, 4, 1, 6), newText: " "), LSPTextEdit(range: lr(1, 7, 1, 10), newText: "()"),
                           LSPTextEdit(range: lr(2, 0, 2, 0), newText: "// 1\n"), LSPTextEdit(range: lr(2, 0, 2, 0), newText: "// 2\n")])
    precondition(d.ns as String == "package a\nfunc f() {}\n// 1\n// 2\nvar x = f\n", "server edits applied: \(d.ns)")
    precondition(d.ns.character(at: d.textView.selectedRange().location) == 102 && d.textView.selectedRange().location == 40, "caret followed: \(d.textView.selectedRange())")
    RunLoop.main.run(until: Date() + 0.02)
    d.undo.undo()
    precondition(d.ns as String == "package a\nfunc  f( ) {}\nvar x = f\n", "one undo step")

    // problems: errors first, F8 steps through this file and wraps; no server means save is a plain save
    let other = URL(fileURLWithPath: "/zzz/z.go") // sorts after the temp folder
    area.problems = [other: [LSPDiagnostic(range: lr(0, 0, 0, 1), severity: 1, message: "z err", source: nil)],
                     d.url: [LSPDiagnostic(range: lr(2, 4, 2, 5), severity: 2, message: "warn x", source: nil),
                             LSPDiagnostic(range: lr(1, 5, 1, 6), severity: 1, message: "err f", source: nil)]]
    precondition(area.allProblems().map(\.diag.message) == ["err f", "z err", "warn x"], "problem order: \(area.allProblems().map(\.diag.message))")
    d.textView.setSelectedRange(NSRange(location: 0, length: 0))
    area.nextProblem(forward: true)
    precondition(d.textView.selectedRange() == NSRange(location: 15, length: 1) && area.ui.hoverText == "err f", "F8: first problem after the caret, message shown")
    area.nextProblem(forward: true)
    precondition(d.textView.selectedRange().location == 28 && area.ui.hoverText == "warn x", "F8 again: the next one")
    area.nextProblem(forward: true)
    precondition(d.textView.selectedRange().location == 15, "F8 wraps")
    area.nextProblem(forward: false)
    precondition(d.textView.selectedRange().location == 28, "Shift-F8 wraps back")
    area.closeHover()
    let wasFormat = UserDefaults.standard.object(forKey: "formatOnSave")
    Prefs.formatOnSave = true
    defer { if let wasFormat { UserDefaults.standard.set(wasFormat, forKey: "formatOnSave") } else { UserDefaults.standard.removeObject(forKey: "formatOnSave") } }
    d.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
    area.saveCurrent()
    precondition(!d.dirty && (try? String(contentsOf: u, encoding: .utf8))?.hasPrefix("xpackage") == true, "format on save without a server saves right away")

    // code actions: a bare Command, a CodeAction with an edit, a disabled one
    let acts = LSPDecode.codeActions([
        ["title": "Organize", "command": "x.organize", "arguments": [1]],
        ["title": "Fix it", "kind": "quickfix", "isPreferred": true, "edit": ["changes": [u.absoluteString: [["range": ["start": ["line": 0, "character": 0], "end": ["line": 0, "character": 1]], "newText": ""]]]]],
        ["title": "Nope", "kind": "refactor", "disabled": ["reason": "no"]],
    ])
    precondition(acts.count == 3 && acts[0].command?["command"] as? String == "x.organize" && acts[0].edit == nil, "a bare Command runs as is")
    precondition(acts[1].preferred && acts[1].kind == "quickfix" && acts[1].edit?.changes.first?.edits.count == 1 && acts[2].disabled, "action fields")
    let beforeFix = d.ns as String
    area.run(acts[1], on: LSPClient(exe: "/usr/bin/true", args: [], root: dir, path: [])) // never started: an edit-only action needs no server
    precondition(d.ns as String == String(beforeFix.dropFirst()), "quick fix edit applied: \(d.ns)")
    // workspace symbols: SymbolInformation, and WorkspaceSymbol whose location has no range
    let ws = LSPDecode.workspaceSymbols([
        ["name": "Foo", "kind": 12, "containerName": "pkg", "location": ["uri": u.absoluteString, "range": ["start": ["line": 3, "character": 5], "end": ["line": 3, "character": 8]]]],
        ["name": "Bar", "kind": 5, "location": ["uri": u.absoluteString]],
        ["name": "bad"],
    ])
    precondition(ws.count == 2 && ws[0].location.range.start.line == 3 && ws[0].container == "pkg" && ws[1].location.range.start.line == 0, "workspace symbols")
}
