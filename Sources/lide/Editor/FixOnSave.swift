import AppKit

/// Fix and format on save with the project's own tool (Biome, Ruff): the unsaved text goes in on stdin, the fixed text comes
/// back on stdout, and lands in the editor before the file is written. Runs only when the project has the tool's config file,
/// the folder is trusted, and Format on save is on. The tool is found on PATH outside the project, like language servers.
struct SaveTool {
    let cmd: String
    let langs: Set<Lang>
    let configs: [String] // looked for from the file's folder up to its project folder
    let steps: [(String) -> [String]] // arguments per run, given the file's path (it picks the parser and the rules)

    static let all = [
        SaveTool(cmd: "biome", langs: [.js, .jsx, .ts, .tsx, .json], configs: ["biome.json", "biome.jsonc"],
                 // not `check`: on stdin, Biome 2.6 check ignores the config's excludes; lint and format keep them. ponytail: no import sorting
                 steps: [{ ["lint", "--write", "--stdin-file-path=\($0)"] }, { ["format", "--stdin-file-path=\($0)"] }]), // safe fixes, then format
        SaveTool(cmd: "ruff", langs: [.python], configs: ["ruff.toml", ".ruff.toml", "pyproject.toml"],
                 steps: [{ ["check", "--fix", "--exit-zero", "--quiet", "--force-exclude", "--extend-unfixable", "F401", "--stdin-filename", $0, "-"] }, // --force-exclude: the config's excludes hold for stdin too; F401 kept: an import saved before its first use stays
                         { ["format", "--quiet", "--force-exclude", "--stdin-filename", $0, "-"] }]),
    ]
    static var exeHook: ((String) -> String?)? // tests: a stand-in for the real tool
    static var onMissing: ((String) -> Void)? // the warning when the project has a config and the tool is not on PATH
    static var warned = Set<String>()

    /// The tool for this file and the folder its config is in; nil when the project has none.
    static func pick(_ d: Doc) -> (tool: SaveTool, exe: String, dir: URL)? {
        guard !d.untitled, !d.large, let lang = d.lang, let top = LSPHub.shared.folder(for: d.url), LSPHub.shared.allowed(d.url) else { return nil }
        let fm = FileManager.default
        for t in all where t.langs.contains(lang) {
            var dir = d.url.deletingLastPathComponent().standardizedFileURL
            while pathInside(dir.path, root: top.standardizedFileURL.path) {
                let hit = t.configs.contains { name in
                    let f = dir.appendingPathComponent(name).path
                    guard fm.fileExists(atPath: f) else { return false }
                    return name != "pyproject.toml" || ((try? String(contentsOfFile: f, encoding: .utf8))?.contains("[tool.ruff") ?? false)
                }
                if hit, let exe = exeHook.map({ $0(t.cmd) }) ?? LSPHub.shared.find(t.cmd) { return (t, exe, dir) }
                if hit, warned.insert(t.cmd).inserted { // once a run; never one inside the project (node_modules/.bin): only the user's own install
                    onMissing?("\(t.cmd) config found but \(t.cmd) is not installed: brew install \(t.cmd). Saved without it.")
                }
                if hit || dir.path == "/" { break }
                dir.deleteLastPathComponent()
            }
        }
        return nil
    }

    /// Every step in turn, off the main thread. nil when a step fails, times out or prints nothing for some text:
    /// a tool's error text must never replace the file.
    static func run(exe: String, steps: [[String]], input: String, cwd: URL, timeout: Double = 2) -> String? {
        var text = input
        for args in steps {
            let p = Process(), inp = Pipe(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            p.currentDirectoryURL = cwd
            p.standardInput = inp
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return nil }
            let data = Data(text.utf8)
            DispatchQueue.global().async { try? inp.fileHandleForWriting.write(contentsOf: data); try? inp.fileHandleForWriting.close() } // a big file fills the pipe: write beside the read
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            let got = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            killer.cancel()
            guard p.terminationReason == .exit, p.terminationStatus == 0, let s = String(data: got, encoding: .utf8), !s.isEmpty || text.isEmpty else { return nil }
            text = s
        }
        return text
    }
}

extension EditorArea {
    /// Save with the project's tool first; false when no tool applies (the caller saves the usual way).
    func saveWithTool(_ d: Doc, save: @escaping () -> Void) -> Bool {
        guard Prefs.formatOnSave, let (tool, exe, dir) = SaveTool.pick(d) else { return false }
        let ver = d.version, text = d.ns as String, full = d.url.path
        // relative to the config's folder: Biome matches excludes against its real cwd, and /var (a link to /private/var) would miss them
        let path = full.hasPrefix(dir.path + "/") ? String(full.dropFirst(dir.path.count + 1)) : full
        DispatchQueue.global().async { [weak self, weak d] in
            let fixed = SaveTool.run(exe: exe, steps: tool.steps.map { $0(path) }, input: text, cwd: dir)
            DispatchQueue.main.async {
                guard let self, let d else { return }
                if d.version == ver, let fixed, fixed != text { self.replaceAll(d, with: fixed) } // typed on meanwhile: that text wins
                save()
            }
        }
        return true
    }

    /// One undoable edit for the part that differs (same start and end kept). The caret keeps its place: shifted when outside
    /// the changed span, else the same line and column (a formatter that touches the top and the bottom must not send it to the top).
    func replaceAll(_ d: Doc, with new: String) {
        let a = d.ns, b = new as NSString
        var pre = 0
        while pre < a.length && pre < b.length && a.character(at: pre) == b.character(at: pre) { pre += 1 }
        var suf = 0
        while suf < a.length - pre && suf < b.length - pre && a.character(at: a.length - 1 - suf) == b.character(at: b.length - 1 - suf) { suf += 1 }
        let edit = (NSRange(location: pre, length: a.length - pre - suf), b.substring(with: NSRange(location: pre, length: b.length - pre - suf)))
        let caret = d.textView.selectedRange().location, origin = d.scroll.contentView.bounds.origin
        let line = Doc.lineIndex(d.starts, caret), col = caret - d.starts[line]
        let lineText = a.substring(with: a.lineRange(for: NSRange(location: caret, length: 0)))
        guard applyEdits(d.textView, [edit]) else { return }
        var at: Int
        if caret < pre { at = caret }
        else if caret > a.length - suf { at = caret + b.length - a.length }
        else {
            // the same line text nearest its old line number (lines added or removed above move it), else that line number
            let s = d.starts, ns = d.ns
            func text(_ i: Int) -> String { ns.substring(with: NSRange(location: s[i], length: (i + 1 < s.count ? s[i + 1] : ns.length) - s[i])) }
            let near = (0...200).lazy.flatMap { k in [line - k, line + k] }.first { $0 >= 0 && $0 < s.count && text($0) == lineText }
            let l = near ?? min(line, s.count - 1) // ponytail: 200 lines either way; a formatter that moves a line further loses the caret's line
            at = min(s[l] + col, l + 1 < s.count ? s[l + 1] - 1 : ns.length)
        }
        d.textView.setSelectedRange(NSRange(location: min(at, d.ns.length), length: 0))
        d.scroll.contentView.scroll(to: origin) // the view stays where it was
        d.scroll.reflectScrolledClipView(d.scroll.contentView)
    }
}

/// Stand-in tools (shell scripts) for the real Biome and Ruff: which tool, the text round trip, and that a failing tool never touches the file.
func fixOnSaveSelfTest() {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("lide-fixsave-\(getpid())").resolvingSymlinksInPath()
    let bin = tmp.appendingPathComponent("bin"), proj = tmp.appendingPathComponent("proj")
    for d in [bin, proj.appendingPathComponent("sub"), proj.appendingPathComponent("py")] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
    let wasBench = Bench.active, wasFormat = UserDefaults.standard.object(forKey: "formatOnSave")
    defer {
        try? fm.removeItem(at: tmp)
        SaveTool.exeHook = nil
        Bench.active = wasBench
        if let wasFormat { UserDefaults.standard.set(wasFormat, forKey: "formatOnSave") } else { UserDefaults.standard.removeObject(forKey: "formatOnSave") }
    }
    Bench.active = true // no language servers
    func script(_ name: String, _ body: String) -> String {
        let u = bin.appendingPathComponent(name)
        try? ("#!/bin/sh\n" + body + "\n").write(to: u, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
        return u.path
    }
    let upper = script("upper", "tr a-z A-Z"), bad = script("bad", "echo 'error: boom'; exit 1"), slow = script("slow", "sleep 5"), silent = script("silent", "cat > /dev/null")
    func put(_ rel: String, _ s: String) -> URL { let u = proj.appendingPathComponent(rel); try? s.write(to: u, atomically: true, encoding: .utf8); return u }
    _ = put("biome.json", "{}")
    let a = put("sub/a.ts", "let x = 1\n"), py = put("py/c.py", "x = 1\n")
    _ = put("py/pyproject.toml", "[project]\nname = 'c'\n")
    LSPHub.shared.reset(root: proj)
    LSPHub.trustForThisRun(proj)

    // the round trip
    precondition(SaveTool.run(exe: upper, steps: [[], []], input: "ab\n", cwd: tmp) == "AB\n", "steps run in turn")
    precondition(SaveTool.run(exe: bad, steps: [[]], input: "ab\n", cwd: tmp) == nil, "a failing tool gives nothing, not its error text")
    precondition(SaveTool.run(exe: silent, steps: [[]], input: "ab\n", cwd: tmp) == nil, "no output for some text: nothing")
    let t0 = Date()
    precondition(SaveTool.run(exe: slow, steps: [[]], input: "ab\n", cwd: tmp, timeout: 0.3) == nil && Date().timeIntervalSince(t0) < 3, "a hung tool is stopped")

    // which tool: the config up the tree, ruff only with [tool.ruff]
    SaveTool.exeHook = { _ in upper }
    let e = EditorArea()
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
    w.contentView = e.view
    let ad = e.open(a)!, pd = e.open(py)!
    precondition(SaveTool.pick(ad)?.tool.cmd == "biome" && SaveTool.pick(ad)?.dir.path == proj.path, "biome.json found above the file")
    precondition(SaveTool.pick(pd) == nil, "pyproject.toml without [tool.ruff]: no ruff")
    _ = put("py/pyproject.toml", "[tool.ruff]\nline-length = 100\n")
    precondition(SaveTool.pick(pd)?.tool.cmd == "ruff", "ruff with [tool.ruff]")

    // save: the fixed text is in the editor and on disk, one undo brings the old text back; a failing tool still saves
    func spin(_ ok: () -> Bool) { let end = Date(timeIntervalSinceNow: 5); while !ok() && Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) } }
    Prefs.formatOnSave = true
    e.show(ad)
    ad.textView.setSelectedRange(NSRange(location: 4, length: 0))
    e.saveCurrent()
    spin { (try? String(contentsOf: a, encoding: .utf8)) == "LET X = 1\n" }
    precondition((try? String(contentsOf: a, encoding: .utf8)) == "LET X = 1\n" && ad.ns as String == "LET X = 1\n" && !ad.dirty, "fixed on save: \(ad.ns)")
    precondition(ad.textView.selectedRange().location <= ad.ns.length, "caret kept in the text")
    ad.undo.undo()
    precondition(ad.ns as String == "let x = 1\n", "one undo: \(ad.ns)")
    // changes at the top and the bottom: a caret in the middle stays on its line and column
    let long = (0..<60).map { "line \($0) zz" }.joined(separator: "\n") + "\n"
    let mid = put("sub/m.ts", long)
    SaveTool.exeHook = { _ in script("ends", "sed -e '1s/line/LINE/' -e '$s/zz/ZZ/' -e '2d'") }
    let md = e.open(mid)!
    let c30 = md.starts[30] + 3
    md.textView.setSelectedRange(NSRange(location: c30, length: 0))
    e.saveCurrent()
    spin { (try? String(contentsOf: mid, encoding: .utf8))?.hasPrefix("LINE") == true }
    let nc = md.textView.selectedRange().location, nl = Doc.lineIndex(md.starts, nc)
    precondition(md.ns.substring(with: md.ns.lineRange(for: NSRange(location: nc, length: 0))).hasPrefix("line 30") && nc - md.starts[nl] == 3,
                 "caret stays at line 30 col 3 (now line \(nl), col \(nc - md.starts[nl]))")
    SaveTool.exeHook = { _ in upper }
    e.show(ad)
    SaveTool.exeHook = { _ in bad }
    e.saveCurrent()
    spin { (try? String(contentsOf: a, encoding: .utf8)) == "let x = 1\n" }
    precondition((try? String(contentsOf: a, encoding: .utf8)) == "let x = 1\n" && ad.ns as String == "let x = 1\n", "a failing tool: saved as typed")
    // the tool missing from PATH: one warning a run, saved the usual way
    var warnings: [String] = []
    SaveTool.exeHook = { _ in nil }
    SaveTool.warned = []
    SaveTool.onMissing = { warnings.append($0) }
    precondition(!e.saveWithTool(ad, save: {}) && !e.saveWithTool(ad, save: {}) && warnings.count == 1 && warnings[0].contains("brew install biome"), "missing: \(warnings)")
    SaveTool.onMissing = nil
    Prefs.formatOnSave = false
    precondition(!e.saveWithTool(ad, save: {}), "format on save off: no tool")
    for d in e.docs { d.dirty = false; _ = e.close(d) }
    print("fix on save selftest ok")
}
