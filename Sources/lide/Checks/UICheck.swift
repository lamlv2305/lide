import AppKit

// MARK: --ui-check

/// Per language: code with a declaration and a use, and an error to type in.
private func uiPlan(_ ext: String) -> (name: String, helper: String, bad: String)? {
    switch ext {
    case "go": ("lideCheckTarget", "\nfunc lideCheckTarget() int { return 1 }\n\nfunc lideCheckUse() int { return lideCheckTarget() }\n", "\nvar lideBad int = \"s\"\n")
    case "ts", "tsx", "mts", "cts": ("lideCheckTarget", "\nfunction lideCheckTarget(): number { return 1 }\n\nfunction lideCheckUse(): number { return lideCheckTarget() }\n", "\nconst lideBad: number = \"s\";\n")
    case "js", "jsx", "mjs", "cjs": ("lideCheckTarget", "\nfunction lideCheckTarget() { return 1 }\n\nfunction lideCheckUse() { return lideCheckTarget() }\n", "\nconst lideBad = ;\n")
    case "rs": ("lide_check_target", "\nfn lide_check_target() -> i32 { 1 }\n\nfn lide_check_use() -> i32 { lide_check_target() }\n", "\nfn lide_bad() { lide_check_target(1); }\n")
    default: nil
    }
}

/// lide --ui-check <file>: the editor UI against a real language server, offscreen, no activation. The file is only edited in memory.
/// Prints one line per feature; returns the exit code (0 unless something FAILed).
func runUICheck(path: String) -> Int32 {
    var fails = 0
    func report(_ feature: String, _ ok: Bool, _ detail: String) { print("\(feature): \(ok ? "OK" : "FAIL") \(detail)"); if !ok { fails += 1 } }
    func wait(_ secs: Double, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(secs)
        while !cond() {
            if Date() > end { return false }
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return true
    }
    func skipAll(_ why: String) -> Int32 { for f in ["diagnostics", "definition", "hover", "completion"] { print("\(f): SKIPPED (\(why))") }; return 0 }

    let src = URL(fileURLWithPath: path).standardizedFileURL
    guard let plan = uiPlan(src.pathExtension.lowercased()) else { return skipAll("no check plan for .\(src.pathExtension)") }
    _ = NSApplication.shared
    NSApplication.shared.setActivationPolicy(.prohibited)
    Bench.active = false
    let hub = LSPHub.shared
    var root = src.deletingLastPathComponent() // the project: nearest folder up with a package file, else the file's own
    var up = root
    while up.path != "/" {
        if ["Package.swift", "go.mod", "Cargo.toml", "package.json"].contains(where: { FileManager.default.fileExists(atPath: up.appendingPathComponent($0).path) }) { root = up; break }
        up = up.deletingLastPathComponent()
    }
    hub.reset(root: root)
    LSPHub.trustForThisRun(root) // a headless flag the user started: trusted until the process ends, not saved
    let area = EditorArea()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = area.view
    window.contentView?.layoutSubtreeIfNeeded()
    var status: StatusInfo?
    area.onStatus = { status = $0 }
    hub.resolvePath()
    area.open(src)
    guard let d = area.current, wait(10, { d.loaded }) else { print("FAIL could not open \(path)"); return 1 }
    guard let cmd = d.server?.cmd else { return skipAll("no language server for this file type") }
    _ = wait(30) { hub.statuses[cmd] != nil && hub.statuses[cmd] != .starting }
    switch hub.statuses[cmd] {
    case .notFound?: return skipAll("\(cmd) not found on PATH")
    case .ready?: break
    default: print("FAIL \(cmd) did not start: \(hub.failure(for: cmd) ?? "no reason given")"); hub.shutdown(); return 1
    }
    let tv = d.textView, ns = d.ns, lm = tv.layoutManager!
    window.makeFirstResponder(tv)

    // real edits through the text view, like typing; the file on disk is never written
    func type(_ s: String) {
        let end = NSRange(location: d.ns.length, length: 0)
        tv.setSelectedRange(end)
        tv.insertText(s, replacementRange: end)
    }
    let base = ns.length
    type(plan.helper)
    let declName = ns.range(of: plan.name, range: NSRange(location: base, length: ns.length - base))
    var use = ns.range(of: plan.name + "()", options: .backwards)
    _ = wait(1.5) { false } // let the server see the helper before the error
    let badAt = ns.length
    type(plan.bad)

    // diagnostics: marks (the squiggle attribute) over the bad code, a gutter dot, counts in the status
    // a squiggle at or after the typed text: an error that was already in the file must not satisfy this
    func markedAfterBad() -> Bool {
        var i = badAt
        while i < ns.length { var run = NSRange(location: 0, length: 0); if lm.temporaryAttribute(.lideDiag, atCharacterIndex: i, longestEffectiveRange: &run, in: NSRange(location: 0, length: ns.length)) is DiagMark { return true }; i = max(NSMaxRange(run), i + 1) }
        return false
    }
    var gotDiag = false
    for _ in 0..<6 where !gotDiag { // keep typing like a person would: rust-analyzer skips edits made while it still loads the workspace
        gotDiag = wait(5) { d.diagCounts.errors > 0 && markedAfterBad() }
        if !gotDiag { type(" "); tv.insertText("", replacementRange: NSRange(location: d.ns.length - 1, length: 1)) }
    }
    let marked = markedAfterBad()
    let dots = d.diagLines(in: NSRange(location: 0, length: ns.length))
    area.emitStatus()
    report("diagnostics", gotDiag && marked && !dots.isEmpty && (status?.errors ?? 0) > 0,
           gotDiag ? "\(d.diagCounts.errors) error(s), squiggle attribute: \(marked), gutter dots: \(dots.count), status errors: \(status?.errors ?? -1), lsp: \(status?.lsp ?? "")" : "no error in 30 s")

    // definition from the use to the declaration
    tv.setSelectedRange(NSRange(location: use.location + 2, length: 0))
    area.goToDefinition()
    let jumped = wait(30) { tv.selectedRange() == declName }
    report("definition", jumped, jumped ? "selected \(plan.name) at \(declName.location)" : "selection stayed at \(tv.selectedRange())")

    // the same through a Cmd-click on the text view (an offscreen window never delivers mouse events, so straight to mouseDown)
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    let g = lm.glyphIndexForCharacter(at: use.location + 2)
    let box = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tv.textContainer!)
    let inWin = tv.convert(NSPoint(x: box.midX + tv.textContainerOrigin.x, y: box.midY + tv.textContainerOrigin.y), to: nil)
    if let e = NSEvent.mouseEvent(with: .leftMouseDown, location: inWin, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { tv.mouseDown(with: e) }
    let clicked = wait(30) { tv.selectedRange() == declName }
    report("cmd-click", clicked, clicked ? "selected \(plan.name)" : "selection stayed at \(tv.selectedRange())")

    // hover on the use
    area.closeHover()
    tv.setSelectedRange(NSRange(location: use.location + 2, length: 0))
    area.showHover()
    let hovered = wait(30) { area.ui.hoverText != nil }
    report("hover", hovered && !(area.ui.hoverText ?? "").isEmpty, hovered ? area.ui.hoverText!.prefix(60).replacingOccurrences(of: "\n", with: " ") : "no popover in 30 s")
    area.closeHover()

    // symbols, references, signature help, formatting
    func ask<T>(_ what: String, _ capability: String, _ send: (LSPClient, @escaping (T) -> Void) -> Void, check: (T) -> (Bool, String)) {
        guard let c = d.lsp, c.supports(capability) else { print("\(what): SKIPPED (server has no \(capability))"); return }
        var got: T?
        send(c) { got = $0 }
        guard wait(30, { got != nil }), let g = got else { report(what, false, "no answer in 30 s"); return }
        let (ok, detail) = check(g)
        report(what, ok, detail)
    }
    ask("symbols", "documentSymbolProvider", { c, done in c.symbols(url: d.url, done: done) }) { (syms: [LSPSymbol]) in
        (syms.contains { $0.name.contains(plan.name) }, "\(syms.count) symbols, has \(plan.name): \(syms.contains { $0.name.contains(plan.name) })")
    }
    let decl = d.position(declName.location + 1)
    ask("references", "referencesProvider", { c, done in c.references(url: d.url, line: decl["line"]!, col: decl["character"]!, done: done) }) { (locs: [LSPLocation]) in
        (locs.count >= 2, "\(locs.count) locations of \(plan.name)")
    }
    if d.lsp?.supports("signatureHelpProvider") == true {
        let call = d.ns.range(of: plan.name + "()", options: .backwards)
        tv.setSelectedRange(NSRange(location: call.location + (plan.name as NSString).length + 1, length: 0))
        area.requestSignature(d)
        let shown = wait(30) { area.ui.sigText != nil }
        report("signature", shown && area.ui.sigText!.contains(plan.name), shown ? area.ui.sigText! : "no hint in 30 s")
        area.closeSignature()
    } else { print("signature: SKIPPED (server has no signatureHelpProvider)") }
    let fmt: (bad: String, good: String)? = switch d.lang {
    case .go: ("\nfunc  lideFmt( ) {}\n", "func lideFmt() {}")
    case .rust: ("\nfn  lide_fmt( ) {}\n", "fn lide_fmt() {}")
    case .ts, .tsx, .js, .jsx: ("\nfunction  lideFmt( ) {}\n", "function lideFmt() {") // tsserver writes { } for empty braces
    default: nil
    }
    if let fmt, area.canFormat(d) {
        type(fmt.bad)
        _ = wait(1) { false }
        var formatted = false
        area.formatDocument(d) { formatted = true }
        let ok = wait(30) { formatted } && (d.ns as String).contains(fmt.good)
        report("format", ok, ok ? "'\(fmt.bad.trimmingCharacters(in: .newlines))' -> '\(fmt.good)'" : "formatted: \(formatted), text has '\(fmt.good)': \((d.ns as String).contains(fmt.good))")
    } else { print("format: SKIPPED (server has no documentFormattingProvider)") }

    ask("project symbols", "workspaceSymbolProvider", { c, done in c.workspaceSymbols(plan.name, done: done) }) { (syms: [LSPWorkspaceSymbol]) in
        let hit = syms.first { $0.name.contains(plan.name) }
        return (hit.map { area.sameFile($0.location.url, d.url) } ?? false, "\(syms.count) symbols, \(plan.name) in this file: \(hit.map { area.sameFile($0.location.url, d.url) } ?? false)")
    }
    // Cmd-. on the literal 1 in the declaration: extract it into a variable, through an edit or a command (then workspace/applyEdit)
    let lit = ns.range(of: "\\b1\\b", options: .regularExpression, range: NSRange(location: declName.location, length: ns.length - declName.location)) // formatting may have split the body
    let la = d.position(lit.location), lb = d.position(lit.location + 1)
    ask("quick fix", "codeActionProvider", { c, done in
        c.codeActions(url: d.url, range: LSPRange(start: LSPPosition(line: la["line"]!, col: la["character"]!), end: LSPPosition(line: lb["line"]!, col: lb["character"]!)),
                      diagnostics: area.problemsFor(d).map(\.raw), done: done)
    }) { (all: [LSPCodeAction]) in
        let actions = all.filter { !$0.disabled }
        var detail = "\(actions.count) actions (\(all.count - actions.count) disabled)"
        guard let a = actions.first(where: { $0.kind.hasPrefix("refactor.extract") && ($0.title.lowercased().contains("variable") || $0.title.lowercased().contains("constant")) }), let c = d.lsp else {
            return (false, detail + ", no extract action: " + actions.prefix(4).map(\.title).joined(separator: ", "))
        }
        let before = d.ns as String
        area.run(a, on: c)
        let changed = wait(10) { (d.ns as String) != before }
        detail += "; '\(a.title)' via \(a.edit != nil ? "edit" : "command + applyEdit"): text changed: \(changed)"
        if changed { _ = wait(0.3) { false }; while d.undo.canUndo && (d.ns as String) != before { d.undo.undo() } }
        return (changed && (d.ns as String) == before, detail + (changed ? ", undone: \((d.ns as String) == before)" : ""))
    }

    use = ns.range(of: plan.name + "()", options: .backwards) // formatting may have moved it

    // completion inside the name of the use; Esc closes it; Tab on a typed prefix inserts the name
    tv.setSelectedRange(NSRange(location: use.location + (plan.name as NSString).length - 3, length: 0))
    area.triggerCompletion()
    let listed = wait(30) { area.ui.list != nil && !area.ui.shown.isEmpty }
    let hasName = area.ui.shown.contains { $0.label.contains(plan.name) }
    area.closeCompletion()
    let partial = "_ = " + String(plan.name.prefix(plan.name.count - 3)), at = use.location
    tv.insertText(partial + "; ", replacementRange: NSRange(location: at, length: 0))
    tv.setSelectedRange(NSRange(location: at + (partial as NSString).length, length: 0))
    area.triggerCompletion()
    let again = wait(30) { area.ui.list != nil && !area.ui.shown.isEmpty }
    if again { area.ui.list?.pick() }
    let line = d.ns.substring(with: d.ns.lineRange(for: NSRange(location: at, length: 0))).trimmingCharacters(in: .whitespacesAndNewlines)
    report("completion", listed && hasName && again && line.contains("_ = " + plan.name), listed ? "list has \(plan.name): \(hasName); Tab on '\(partial)' -> '\(line.suffix(70))'" : "no list in 30 s")

    // completion while typing: the list opens, then each letter refilters at once (no wait for the server)
    let start0 = "_ = " + String(plan.name.prefix(2)) + "; "
    tv.insertText(start0, replacementRange: NSRange(location: at, length: 0))
    var caret = at + (start0 as NSString).length - 2
    tv.setSelectedRange(NSRange(location: caret, length: 0))
    let t0 = Date()
    area.triggerCompletion()
    let opened = wait(30) { area.ui.list != nil && !area.ui.shown.isEmpty }
    let firstMs = Int(Date().timeIntervalSince(t0) * 1000)
    var stale = 0
    for ch in plan.name.dropFirst(2).prefix(4) { // a fast typist: a letter every 40 ms
        tv.insertText(String(ch), replacementRange: NSRange(location: caret, length: 0)); caret += 1
        let typed = d.ns.substring(with: NSRange(location: area.ui.wordStart, length: caret - area.ui.wordStart)).lowercased()
        if area.ui.shown.isEmpty || !area.ui.shown.allSatisfy({ $0.label.lowercased().contains(typed) }) { stale += 1 }
        _ = wait(0.04) { false }
    }
    let t1 = Date()
    let settled = wait(10) { area.ui.list != nil && area.ui.shown.contains { $0.label.contains(plan.name) } }
    report("completion typing", opened && stale == 0 && settled,
           "first list \(firstMs) ms; stale after \(stale) of 4 keys; name listed \(Int(Date().timeIntervalSince(t1) * 1000)) ms after the last key")
    area.closeCompletion()

    // completion while typing without a pause: the list should show before the typing stops
    let start1 = "_ = l; "
    tv.insertText(start1, replacementRange: NSRange(location: at, length: 0))
    caret = at + (start1 as NSString).length - 2
    tv.setSelectedRange(NSRange(location: caret, length: 0))
    let t2 = Date()
    var shownAt: Int?
    for ch in plan.name.dropFirst(1).prefix(6) { // a letter every 60 ms, as the key path does it
        tv.insertText(String(ch), replacementRange: NSRange(location: caret, length: 0)); caret += 1
        if area.ui.list == nil { area.autoComplete(d) }
        _ = wait(0.06) { false }
        if shownAt == nil, area.ui.list != nil { shownAt = Int(Date().timeIntervalSince(t2) * 1000) }
    }
    let typingMs = Int(Date().timeIntervalSince(t2) * 1000)
    if shownAt == nil, wait(10, { area.ui.list != nil }) { shownAt = Int(Date().timeIntervalSince(t2) * 1000) }
    report("completion no pause", (shownAt ?? .max) < typingMs, "typing took \(typingMs) ms; list shown at \(shownAt.map { "\($0) ms" } ?? "never")")
    area.closeCompletion()

    // find bar: opens, counts, steps
    area.showFind()
    area.findBar.set(query: plan.name)
    area.runFind()
    let found = wait(10) { area.ui.matches.count >= 2 }
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    area.findNext()
    report("find", found && tv.selectedRange().length == (plan.name as NSString).length, "\(area.ui.matches.count) matches, next selects \(tv.selectedRange())")

    // replace: all matches in one edit, then the text is the same as a plain string replace
    area.showFind(replace: true)
    let before = d.ns as String
    area.findBar.set(query: plan.name)
    area.findBar.setReplacement(plan.name + "R")
    let want = before.replacingOccurrences(of: plan.name, with: plan.name + "R")
    var n = -1
    area.replaceAll { n = $0 }
    _ = wait(10) { n >= 0 }
    report("replace", n >= 2 && (d.ns as String) == want, "\(n) replaced, text matches a plain replace: \((d.ns as String) == want)")
    area.closeFind()

    // rename the (replaced) name everywhere through the server
    if let c = d.lsp, c.supports("renameProvider") {
        let old = plan.name + "R", new = plan.name + "Q"
        let at = d.position(d.ns.range(of: old).location + 1)
        var reply: (LSPWorkspaceEdit?, String?)?
        c.rename(url: d.url, line: at["line"]!, col: at["character"]!, to: new) { reply = ($0, $1) }
        if wait(30, { reply != nil }) { area.applyRename(reply!.0, error: reply!.1) }
        let text = d.ns as String
        report("rename", reply != nil && !text.contains(old) && text.contains(new), reply == nil ? "no answer in 30 s" : "\(old) left: \(text.contains(old)), \(new) in text: \(text.contains(new)) \(reply!.1 ?? "")")
    } else { print("rename: SKIPPED (server has no renameProvider)") }

    // status bar menu: says where the server binary is; Restart gives a new process that gets ready again
    let titles = area.lspMenu().items.map(\.title)
    let bin = hub.exe(for: cmd) ?? ""
    let pid = hub.statuses[cmd]
    area.restartServer(cmd)
    let restarted = hub.exe(for: cmd) != nil && wait(30) { hub.statuses[cmd] == .ready } && d.lsp != nil
    report("lsp menu", pid == .ready && titles.contains { $0.hasPrefix("\(cmd): running") } && titles.contains { $0.hasPrefix("Binary: ") } && FileManager.default.isExecutableFile(atPath: bin) && restarted,
           "\(titles.first ?? ""), \(bin), restart ready: \(restarted)")

    hub.shutdown()
    return fails > 0 ? 1 : 0
}
