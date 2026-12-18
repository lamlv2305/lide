import AppKit

/// --lsp-check on a Go file: Quick Fix (Cmd-.) offers gopls' "Fill" on an empty struct literal, and running it fills the fields.
func goActionsCheck(_ client: LSPClient, _ d: Doc, _ url: URL, _ report: (String, Bool, String) -> Void) {
    func wait(_ s: Double, _ ok: () -> Bool) -> Bool { let end = Date() + s; while !ok() { if Date() > end { return false }; RunLoop.main.run(until: Date() + 0.05) }; return true }
    let ts = d.textView.textStorage!
    ts.replaceCharacters(in: NSRange(location: ts.length, length: 0), with: "\ntype lideFill struct {\n\tA int\n\tB string\n}\n\nvar lideFilled = lideFill{}\n")
    let ns = d.ns, at = ns.range(of: "lideFill{}", options: .backwards).location + 9 // between the braces
    let p = d.position(at)
    let r = LSPRange(start: LSPPosition(line: p["line"]!, col: p["character"]!), end: LSPPosition(line: p["line"]!, col: p["character"]!))
    var acts: [LSPCodeAction]?
    _ = wait(2) { false } // let the server read the edit
    client.codeActions(url: url, range: r, diagnostics: []) { acts = $0 }
    guard wait(30, { acts != nil }) else { report("fillStruct", false, "no reply in 30 s"); return }
    for a in acts! { print("  action: \(a.title) [\(a.kind)] edit=\(a.edit != nil) command=\(a.command?["command"] ?? "-")") }
    guard let fill = acts!.first(where: { $0.title.hasPrefix("Fill") }) else { report("fillStruct", false, "no Fill action"); return }
    var applied: [LSPWorkspaceEdit] = []
    let was = client.onApplyEdit
    client.onApplyEdit = { e in applied.append(e); return false } // look, don't change the file
    defer { client.onApplyEdit = was }
    let a = fill
    if let cmd = a.command { client.executeCommand(cmd) }
    _ = wait(10) { a.edit != nil || !applied.isEmpty }
    let edits = (a.edit?.changes ?? []) + applied.flatMap(\.changes)
    let text = edits.flatMap(\.edits).map(\.newText).joined()
    report("fillStruct", text.contains("A:") && text.contains("B:"), "\(fill.title): \(text.replacingOccurrences(of: "\n", with: " ").prefix(80))")
}
