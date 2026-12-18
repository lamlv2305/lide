import AppKit

// MARK: --lsp-check

private func lspWait(_ secs: Double, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(secs)
    while !cond() {
        if Date() > end { return false }
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    return true
}

/// Per language: a helper (declaration + use) appended to a scratch copy, and an error to type in later.
private func lspPlan(_ ext: String) -> (langId: String, server: (cmd: String, args: [String])?, name: String, helper: String, bad: String)? {
    switch ext {
    case "go":
        return ("go", nil, "lideCheckTarget", "\nfunc lideCheckTarget() int { return 1 }\n\nfunc lideCheckUse() int { return lideCheckTarget() }\n", "\nvar lideBad int = \"s\"\n")
    case "ts", "tsx", "mts", "cts":
        return (ext == "tsx" ? "typescriptreact" : "typescript", nil, "lideCheckTarget",
                "\nfunction lideCheckTarget(): number { return 1 }\n\nfunction lideCheckUse(): number { return lideCheckTarget() }\n", "\nconst lideBad: number = \"s\";\n")
    case "js", "jsx", "mjs", "cjs":
        return (ext == "jsx" ? "javascriptreact" : "javascript", nil, "lideCheckTarget",
                "\nfunction lideCheckTarget() { return 1 }\n\nfunction lideCheckUse() { return lideCheckTarget() }\n", "\nconst lideBad = ;\n")
    case "rs":
        return ("rust", nil, "lide_check_target",
                "\nfn lide_check_target() -> i32 { 1 }\n\nfn lide_check_use() -> i32 { lide_check_target() }\n", "\nfn lide_bad() { lide_check_target(1); }\n")
    default: return nil
    }
}

/// lide --lsp-check <file>: run every LSP feature against a scratch copy of the file, print one line each, exit non-zero on any FAIL. No window.
func lspCheck(_ path: String) -> Never {
    lspSelfTest()
    print("lspSelfTest: OK")
    let src = URL(fileURLWithPath: path).standardizedFileURL
    guard let orig = try? String(contentsOf: src, encoding: .utf8) else { print("can't read \(path)"); exit(1) }
    guard let plan = lspPlan(src.pathExtension.lowercased()) else { print("no language server known for .\(src.pathExtension)"); exit(0) }

    // scratch copy: the file plus its siblings and project markers; the user's files are never written
    let fm = FileManager.default
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-lsp-check-\(getpid())")
    try? fm.removeItem(at: scratch)
    try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
    func cleanup() { try? fm.removeItem(at: scratch) }
    let dir = src.deletingLastPathComponent()
    let markers = ["go.mod", "go.sum", "package.json", "tsconfig.json", "Cargo.toml"]
    // keep the file where it sits under the nearest project root (a crate wants src/main.rs, not main.rs next to Cargo.toml)
    var base = dir
    while base.path != "/", !markers.contains(where: { fm.fileExists(atPath: base.appendingPathComponent($0).path) }) { base = base.deletingLastPathComponent() }
    if base.path == "/" { base = dir }
    let rel = String(dir.path.dropFirst(base.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let into = rel.isEmpty ? scratch : scratch.appendingPathComponent(rel)
    try? fm.createDirectory(at: into, withIntermediateDirectories: true)
    let nm = base.appendingPathComponent("node_modules")
    if fm.fileExists(atPath: nm.path) { try? fm.createSymbolicLink(at: scratch.appendingPathComponent("node_modules"), withDestinationURL: nm) } // the project's own TypeScript, read only
    var up = base
    while up.path != "/" {
        for m in markers where fm.fileExists(atPath: up.appendingPathComponent(m).path) && !fm.fileExists(atPath: scratch.appendingPathComponent(m).path) {
            try? fm.copyItem(at: up.appendingPathComponent(m), to: scratch.appendingPathComponent(m))
        }
        up = up.deletingLastPathComponent()
    }
    for f in ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])) ?? []).prefix(100)
    where !f.lastPathComponent.hasPrefix(".") && f != src && !fm.fileExists(atPath: into.appendingPathComponent(f.lastPathComponent).path) {
        let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        if v?.isRegularFile == true, (v?.fileSize ?? 0) < 1_000_000 { try? fm.copyItem(at: f, to: into.appendingPathComponent(f.lastPathComponent)) }
    }
    if plan.langId == "go", !fm.fileExists(atPath: scratch.appendingPathComponent("go.mod").path) {
        try? "module lidecheck\n\ngo 1.21\n".write(to: scratch.appendingPathComponent("go.mod"), atomically: true, encoding: .utf8)
    }
    let url = into.appendingPathComponent(src.lastPathComponent)
    let text = orig + plan.helper
    try? text.write(to: url, atomically: true, encoding: .utf8)

    _ = NSApplication.shared
    let hub = LSPHub.shared
    hub.reset(root: scratch)
    LSPHub.trustForThisRun(scratch)
    let d = Doc(url: url, text: text)
    guard let server = plan.server ?? d.server else { print("no language server known for .\(src.pathExtension)"); cleanup(); exit(0) }
    var tokenCount: Int?
    hub.onTokens = { d in tokenCount = d.tokens.count }
    var diags: [LSPDiagnostic] = []
    hub.onDiagnostics = { u, list in if u.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path { diags = list } }
    hub.attach(d, server: plan.server, langId: plan.langId)
    hub.resolvePath()
    var fails = 0
    func report(_ feature: String, _ ok: Bool, _ detail: String) {
        print("\(feature): \(ok ? "OK" : "FAIL") \(detail)")
        if !ok { fails += 1 }
    }
    func finish() -> Never { hub.shutdown(); cleanup(); exit(fails > 0 ? 1 : 0) }

    guard lspWait(30, { hub.statuses[server.cmd] != nil && hub.statuses[server.cmd] != .starting }) else { print("FAIL timeout: \(server.cmd) never started"); fails += 1; finish() }
    switch hub.statuses[server.cmd]! {
    case .notFound: print("\(server.cmd) not found"); cleanup(); exit(0)
    case .crashed: print("FAIL \(server.cmd) crashed"); fails += 1; finish()
    default: break
    }
    guard let client = d.lsp else { print("FAIL no client"); fails += 1; finish() }

    let got = lspWait(30) { tokenCount != nil }
    report("semanticTokens", got && tokenCount! > 0, got ? "\(tokenCount!) tokens" : "no reply in 30 s")
    for (r, t) in d.tokens.prefix(5) { print("  \(t): \((text as NSString).substring(with: r))") }

    // findings in the file as it is (linters such as gopls' staticcheck), before the typed error: a type error stops them
    _ = lspWait(5) { !diags.isEmpty }
    print("findings: \(diags.count)")
    for dg in diags.prefix(8) { print("  \(dg.range.start.line + 1) \(dg.source ?? "-"): \(dg.message.prefix(60))") }

    // incremental sync: type an error at the end of the file, then expect a diagnostic and no resync
    let at = (text as NSString).length
    d.textView.textStorage?.replaceCharacters(in: NSRange(location: at, length: 0), with: plan.bad)
    // no client.edit here: the Doc feeds every storage edit to its client itself (didProcessEditing)
    let plantedLine = LSPLineIndex(text as NSString).position(at).line + 1 // bad starts with a newline; errors already in the file do not count
    let isPlanted: (LSPDiagnostic) -> Bool = { $0.severity == 1 && $0.range.start.line >= plantedLine }
    var gotDiag = false
    for _ in 0..<6 where !gotDiag { // keep typing: rust-analyzer skips edits made while it still loads the workspace
        gotDiag = lspWait(5) { diags.contains(where: isPlanted) }
        if !gotDiag, let ts = d.textView.textStorage {
            ts.replaceCharacters(in: NSRange(location: ts.length, length: 0), with: " ")
            ts.replaceCharacters(in: NSRange(location: ts.length - 1, length: 1), with: "")
        }
    }
    let first = diags.first(where: isPlanted)
    report("diagnostics", gotDiag, gotDiag ? "\(diags.count) total, first error line \(first!.range.start.line + 1): \(first!.message.prefix(60))" : "no error published in 30 s")
    _ = lspWait(1.2) { false } // let the verify pass run
    report("incrementalSync", client.resyncs == 0, "syncKind=\(client.syncKind) resyncs=\(client.resyncs)")

    // symbol queries on the helper code (above the typed error, so positions are unchanged)
    let ns = text as NSString
    let idx = LSPLineIndex(ns)
    let declLine = idx.position(ns.range(of: plan.name).location).line
    let use = ns.range(of: plan.name + "()", options: .backwards)
    let onUse = idx.position(use.location + 2)

    var locs: [LSPLocation]?
    client.definition(url: url, line: onUse.line, col: onUse.col) { locs = $0 }
    let gotDef = lspWait(30) { locs != nil }
    let defOK = locs?.contains { $0.url.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path && $0.range.start.line == declLine } ?? false
    report("definition", gotDef && defOK, gotDef ? "\(locs!.count) location(s), want line \(declLine + 1)" : "no reply in 30 s")

    var hoverText: String?? = nil
    client.hover(url: url, line: onUse.line, col: onUse.col) { hoverText = .some($0) }
    let gotHover = lspWait(30) { hoverText != nil }
    let hv = hoverText ?? nil
    report("hover", gotHover && !(hv ?? "").isEmpty, gotHover ? "\((hv ?? "(none)").prefix(60).replacingOccurrences(of: "\n", with: " "))" : "no reply in 30 s")

    var marks: [LSPRange]?
    client.documentHighlight(url: url, line: onUse.line, col: onUse.col) { marks = $0 }
    let gotMarks = lspWait(30) { marks != nil }
    report("documentHighlight", gotMarks && (marks?.count ?? 0) >= 2, gotMarks ? "\(marks!.count) places, want the declaration and the use" : "no reply in 30 s")

    var hints: [LSPInlayHint]?
    client.inlayHints(url: url, range: LSPRange(start: LSPPosition(line: 0, col: 0), end: idx.position(ns.length))) { hints = $0 }
    let gotHints = lspWait(30) { hints != nil }
    report("inlayHints", gotHints, gotHints ? "\(hints!.count) hints\(hints!.first.map { ", first: \($0.label) at line \($0.pos.line + 1)" } ?? "")" : "no reply in 30 s")

    if plan.langId == "go" { goActionsCheck(client, d, url, report) }

    var comp: LSPCompletionList?
    let cp = idx.position(use.location + (plan.name as NSString).length - 3)
    client.completion(url: url, line: cp.line, col: cp.col) { comp = $0 }
    let gotComp = lspWait(30) { comp != nil }
    let hasName = comp?.items.contains { $0.label.contains(plan.name) } ?? false
    report("completion", gotComp && hasName, gotComp ? "\(comp!.items.count) items, incomplete=\(comp!.isIncomplete), has \(plan.name): \(hasName)" : "no reply in 30 s")
    finish()
}
