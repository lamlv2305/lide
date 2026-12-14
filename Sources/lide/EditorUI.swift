import AppKit

// Editor UI glue: find bar, diagnostics, go to definition, hover, completion, status. Everything LSP-related here is async,
// never blocks main, and drops a reply when the doc changed or the pointer/caret moved on.

extension NSAttributedString.Key { static let lideDiag = NSAttributedString.Key("lide.diagnostic") }

/// One diagnostic over a run of text, kept as a layout-manager temporary attribute so it follows edits.
final class DiagMark: NSObject {
    let severity: Int
    let message: String
    init(_ severity: Int, _ message: String) { self.severity = severity; self.message = message }
}

extension Pal {
    func severity(_ s: Int) -> NSColor { s == 1 ? error : s == 2 ? warn : s == 3 ? info : hint }
}

final class EditorUIState {
    // find
    var matches: [NSRange] = []
    var findToken = 0
    var replacing = false // a Replace All is being built
    var stepToken = 0 // latest background Find Next in a window (large file or list not ready)
    var emptyHit: (range: NSRange, edits: Int)? // zero-length match Replace selected (a caret looks like no selection)
    var findPainted = NSRange(location: 0, length: 0)
    var findWork: DispatchWorkItem?
    // hover
    var hover: HoverPopover?
    var hoverTimer: Timer?
    var hoverToken = 0
    var hoverText: String? // what the popover shows (tests)
    // signature help
    var sig: HoverPopover?
    var sigToken = 0
    var sigText: String? // the label shown (tests)
    // completion
    var list: CompletionList?
    var items: [LSPCompletionItem] = []
    var shown: [LSPCompletionItem] = []
    var wordStart = 0
    var incomplete = false
    var compToken = 0
}

// MARK: text helpers

extension Doc {
    /// Character offset of an LSP position, clamped to its line.
    func offset(line: Int, col: Int) -> Int {
        let s = starts
        guard !s.isEmpty else { return 0 }
        let l = min(max(line, 0), s.count - 1)
        let end = l + 1 < s.count ? s[l + 1] - 1 : ns.length
        return min(s[l] + max(col, 0), max(end, s[l]))
    }

    func nsRange(_ r: LSPRange) -> NSRange {
        let a = offset(line: r.start.line, col: r.start.col), b = offset(line: r.end.line, col: r.end.col)
        return NSRange(location: a, length: max(0, b - a))
    }

    /// Worst severity per line, for the gutter dots, from the marks inside chars.
    func diagLines(in chars: NSRange) -> [Int: Int] {
        guard let lm = textView.layoutManager, chars.length > 0 else { return [:] }
        let s = starts
        var out: [Int: Int] = [:]
        var i = chars.location
        while i < NSMaxRange(chars) {
            var run = NSRange(location: 0, length: 0)
            if let m = lm.temporaryAttribute(.lideDiag, atCharacterIndex: i, longestEffectiveRange: &run, in: chars) as? DiagMark {
                let l0 = Doc.lineIndex(s, run.location), l1 = Doc.lineIndex(s, max(run.location, NSMaxRange(run) - 1))
                for l in l0...l1 { out[l] = min(out[l] ?? 9, m.severity) }
            }
            i = max(NSMaxRange(run), i + 1)
        }
        return out
    }

    func diagMark(at i: Int) -> DiagMark? {
        guard i >= 0, i < ns.length else { return nil }
        return textView.layoutManager?.temporaryAttribute(.lideDiag, atCharacterIndex: i, effectiveRange: nil) as? DiagMark
    }

    /// Caret/character box in text view coordinates.
    func caretRect(_ loc: Int) -> NSRect {
        let tv = textView, o = tv.textContainerOrigin
        guard let lm = tv.layoutManager, ns.length > 0 else { return NSRect(x: o.x, y: o.y, width: 1, height: 18) }
        let g = lm.glyphIndexForCharacter(at: min(loc, ns.length - 1))
        let lf = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        return NSRect(x: lf.minX + lm.location(forGlyphAt: g).x + o.x, y: lf.minY + o.y, width: 1, height: lf.height)
    }

    func isWordChar(at i: Int) -> Bool {
        guard i >= 0, i < ns.length else { return false }
        let c = ns.character(at: i)
        return c == 95 || c == 36 || (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c > 127
    }

    func wordStart(_ caret: Int) -> Int {
        var i = caret
        while i > 0 && isWordChar(at: i - 1) { i -= 1 }
        return i
    }
}

/// Find options to matches. nil: the pattern does not compile.
enum FindEngine {
    static func regex(_ o: FindOptions) -> NSRegularExpression? {
        guard !o.query.isEmpty else { return nil }
        var p = o.regex ? o.query : NSRegularExpression.escapedPattern(for: o.query)
        if o.wholeWord { p = "\\b(?:" + p + ")\\b" }
        return try? NSRegularExpression(pattern: p, options: o.matchCase ? [.anchorsMatchLines] : [.caseInsensitive, .anchorsMatchLines]) // ^ and $ are per line, as in an editor
    }

    static func matches(_ s: NSString, _ o: FindOptions, limit: Int = 50_000) -> [NSRange]? {
        guard let re = regex(o) else { return nil }
        var out: [NSRange] = []
        re.enumerateMatches(in: s as String, options: [], range: NSRange(location: 0, length: s.length)) { m, _, stop in
            if let r = m?.range, r.length > 0 { out.append(r); if out.count >= limit { stop.pointee = true } }
        }
        return out
    }
}

/// Completion rows: items whose label starts with what was typed first, then the ones that contain it.
func completionFilter(_ items: [LSPCompletionItem], prefix: String, limit: Int = 200) -> [LSPCompletionItem] {
    guard !prefix.isEmpty else { return Array(items.prefix(limit)) }
    let p = prefix.lowercased()
    var starts: [LSPCompletionItem] = [], rest: [LSPCompletionItem] = []
    for it in items {
        let l = it.label.lowercased()
        if l.hasPrefix(p) { starts.append(it) } else if l.contains(p) { rest.append(it) }
    }
    return Array((starts + rest).prefix(limit))
}

/// Snippet placeholders with a default keep the default, bare ones go away. Plain text is left alone.
func stripSnippet(_ s: String) -> String {
    guard s.contains("$") else { return s }
    var out = s.replacingOccurrences(of: #"\$\{\d+:([^}]*)\}"#, with: "$1", options: .regularExpression)
    out = out.replacingOccurrences(of: #"\$\{\d+\}|\$\d+"#, with: "", options: .regularExpression)
    return out
}

func languageName(_ l: Lang) -> String {
    switch l {
    case .go: "Go"
    case .rust: "Rust"
    case .js: "JavaScript"
    case .jsx: "JSX"
    case .ts: "TypeScript"
    case .tsx: "TSX"
    case .md: "Markdown"
    case .json: "JSON"
    case .yaml: "YAML"
    case .swift: "Swift"
    case .c: "C"
    case .cpp: "C++"
    case .python: "Python"
    case .solidity: "Solidity"
    case .java: "Java"
    case .lua: "Lua"
    case .ruby: "Ruby"
    case .zig: "Zig"
    case .bash: "Shell Script"
    }
}

/// "42" or "42:7" or "42,7" -> (line, column), both 1-based; nil when there is no line number.
func parseLineCol(_ q: String) -> (Int, Int)? {
    let parts = q.split(whereSeparator: { $0 == ":" || $0 == "," }).map { Int($0.trimmingCharacters(in: .whitespaces)) }
    guard let l = parts.first ?? nil, l > 0 else { return nil }
    return (l, parts.count > 1 ? max(parts[1] ?? 1, 1) : 1)
}

/// Menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
    func performAction() { run() } // tests
}

// MARK: EditorArea: wiring

/// Right-click on the tab bar: the menu is filled when it opens and acts on the active tab (the bar's hit test is private).
extension EditorArea: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if let d = current {
            let src = tabMenu(d)
            for i in src.items { src.removeItem(i); menu.addItem(i) }
        }
    }
}

extension EditorArea {
    func wireUI() {
        let hub = LSPHub.shared
        hub.onDiagnostics = { [weak self] url, list in self?.diagnostics(url, list) }
        hub.onStatus = { [weak self] _, _ in self?.emitStatus() }
        hub.onApplyEdit = { [weak self] e in self?.applyWorkspaceEdit(e) ?? false }
        NotificationCenter.default.addObserver(forName: LSPHub.trustDidChange, object: hub, queue: .main) { [weak self] _ in self?.emitStatus() }
        let m = NSMenu()
        m.delegate = self
        tabBar.menu = m
        findBar.onChange = { [weak self] _ in self?.runFind() }
        findBar.onNext = { [weak self] in self?.findNext() }
        findBar.onPrev = { [weak self] in self?.findPrevious() }
        findBar.onClose = { [weak self] in self?.closeFind() }
        findBar.onReplace = { [weak self] in self?.replaceCurrent() }
        findBar.onReplaceAll = { [weak self] in self?.replaceAll() }
    }

    func wire(_ d: Doc) {
        guard let tv = d.textView as? EditorTextView else { return }
        tv.onFinder = { [weak self] tag in self?.finder(tag) }
        tv.onKey = { [weak self, weak d] e in
            guard let self, let d else { return false }
            return self.handleKey(e, d)
        }
        tv.onCmdClick = { [weak self] i in self?.goToDefinition(at: i); return true }
        tv.onHover = { [weak self] i in self?.hoverMoved(i) }
        d.gutterMenu = { [weak self, weak d] line in d.flatMap { self?.hunkMenu($0, line: line) } }
    }

    // MARK: git changes

    /// The changed block at a line: a block of new or changed lines that holds it, or lines deleted just above it.
    func hunk(_ d: Doc, line: Int) -> (base: Range<Int>, cur: Range<Int>)? {
        guard let base = d.base else { return nil }
        let cur = hashLines(d.textView.string)
        return lineHunks(base, cur).first { $0.cur.isEmpty ? min($0.cur.lowerBound, cur.count - 1) == line : $0.cur.contains(line) }
    }

    /// Put git's lines back for the block at line. One undo step.
    @discardableResult
    func revertHunk(_ d: Doc, line: Int) -> Bool {
        guard let h = hunk(d, line: line), let old = d.baseLines else { return false }
        let s = d.starts, eol = d.crlf ? "\r\n" : "\n", n = d.ns.length
        let start = h.cur.lowerBound < s.count ? s[h.cur.lowerBound] : n
        let end = h.cur.upperBound < s.count ? s[h.cur.upperBound] : n
        let lines = old[h.base]
        var text: String
        if h.cur.isEmpty, h.cur.lowerBound >= s.count { // deleted after the last line, which has no break
            text = eol + lines.joined(separator: eol)
        } else {
            text = lines.map { $0 + eol }.joined()
            if h.cur.upperBound >= s.count, h.base.upperBound >= old.count, !text.isEmpty { text.removeLast() } // the file's last line has no break ("\r\n" is one Character)
        }
        guard applyEdits(d.textView, [(NSRange(location: start, length: end - start), text)]) else { return false }
        d.textView.setSelectedRange(NSRange(location: start, length: 0))
        return true
    }

    func revertAtCaret() {
        guard let d = current else { return }
        if !revertHunk(d, line: Doc.lineIndex(d.starts, d.textView.selectedRange().location)) { NSSound.beep() }
    }

    func hunkMenu(_ d: Doc, line: Int) -> NSMenu? {
        guard let h = hunk(d, line: line), let old = d.baseLines else { return nil }
        let m = NSMenu()
        let shown = old[h.base].prefix(12)
        if shown.isEmpty {
            m.addItem(withTitle: "Added lines: git has nothing here", action: nil, keyEquivalent: "").isEnabled = false
        } else {
            m.addItem(withTitle: h.cur.isEmpty ? "Deleted here:" : "Before:", action: nil, keyEquivalent: "").isEnabled = false
            for l in shown {
                let i = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                i.attributedTitle = NSAttributedString(string: l.isEmpty ? " " : String(l.prefix(120)), attributes: [.font: Style.mono])
                i.isEnabled = false
                m.addItem(i)
            }
            if h.base.count > shown.count { m.addItem(withTitle: "… \(h.base.count - shown.count) more lines", action: nil, keyEquivalent: "").isEnabled = false }
        }
        m.addItem(.separator())
        m.addItem(ActionItem("Revert Change") { [weak self, weak d] in if let self, let d { self.revertHunk(d, line: line) } })
        return m
    }

    // contract for the command palette
    func closeTab() { closeCurrent() }
    func nextTab() { cycle(1) }
    func prevTab() { cycle(-1) }

    func openFile(_ url: URL, select: NSRange?) {
        if let d = docs.first(where: { sameFile($0.url, url) }) { show(d) } else { open(url) }
        guard let d = docs.first(where: { sameFile($0.url, url) }), let r = select else { return }
        whenLoaded(d) { [weak d] in
            guard let d else { return }
            let r = NSIntersectionRange(r, NSRange(location: 0, length: d.ns.length))
            d.textView.setSelectedRange(r)
            d.textView.scrollRangeToVisible(r)
        }
    }

    func sameFile(_ a: URL, _ b: URL) -> Bool { a == b || a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }

    /// Every occurrence of query in each file's current text, as rg's --fixed-strings --smart-case found them.
    /// Files open as background tabs, left unsaved; one undo step per file. done: replacements made, files skipped (read-only).
    func replaceInFiles(_ query: String, with r: String, in urls: [URL], done: @escaping (_ count: Int, _ skipped: [String]) -> Void) {
        let opts: NSString.CompareOptions = query.contains(where: \.isUppercase) ? [.literal] : [.literal, .caseInsensitive]
        var count = 0, skipped: [String] = [], left = urls.count
        func finish() { left -= 1; if left == 0 { done(count, skipped) } }
        guard !query.isEmpty, !urls.isEmpty else { done(0, []); return }
        for u in urls {
            guard let d = docs.first(where: { sameFile($0.url, u) }) ?? open(u, show: false) else { skipped.append(u.lastPathComponent); finish(); continue }
            whenLoaded(d) { [weak d] in
                defer { finish() }
                guard let d, d.loaded else { return }
                guard d.readOnlyReason == nil, !d.large else { skipped.append(d.url.lastPathComponent); return }
                let s = d.ns
                var edits: [(NSRange, String)] = [], at = 0
                while at < s.length {
                    let f = s.range(of: query, options: opts, range: NSRange(location: at, length: s.length - at))
                    if f.location == NSNotFound { break }
                    edits.append((f, r))
                    at = NSMaxRange(f)
                }
                if !edits.isEmpty, applyEdits(d.textView, edits) { count += edits.count }
            }
        }
    }

    func whenLoaded(_ d: Doc, _ tries: Int = 300, _ f: @escaping () -> Void) {
        if d.loaded { f() } else if tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.whenLoaded(d, tries - 1, f) } }
    }

    // MARK: status

    func statusInfo() -> StatusInfo {
        guard let d = current else { return StatusInfo() }
        let caret = d.textView.selectedRange().location
        let p = d.position(caret)
        var lsp = "", look = StatusInfo.LSPLook.none
        if !d.large, let st = LSPHub.shared.status(for: d) {
            switch st {
            case .restricted: lsp = "Restricted"
            case .server(let s):
                let cmd = d.server?.cmd ?? "", name = (cmd as NSString).lastPathComponent // a user server may be a full path
                switch s {
                case .ready: lsp = name; look = .ready
                case .starting: lsp = name + ": starting"; look = .busy
                case .notFound: lsp = name + ": not found"; look = .bad
                case .crashed: lsp = name + (LSPHub.shared.failure(for: cmd, at: d.url) == "exited twice" ? ": crashed" : ": failed"); look = .bad
                }
            }
        }
        // Col counts a tab as the columns it covers, like VS Code; on a huge line just the character offset
        let ch = p["character"] ?? 0, lineStart = caret - ch
        let col = ch <= 10_000 ? Indent.column(d.ns, from: lineStart, to: caret, tab: Prefs.tabSize) : ch
        let sel = d.textView.selectedRanges.map(\.rangeValue)
        return StatusInfo(errors: d.diagCounts.errors, warnings: d.diagCounts.warnings, line: (p["line"] ?? 0) + 1, col: col + 1,
                          lang: d.viewer.map { Viewer.info($0, d.url) } ?? d.langName, lsp: lsp, lspLook: look,
                          selected: sel.reduce(0) { $0 + $1.length }, cursors: sel.count + ((d.textView as? EditorTextView)?.extraCarets.count ?? 0),
                          indent: d.usesTabs ? "Tab Size: \(Prefs.tabSize)" : "Spaces: \(d.indentStep)",
                          encoding: d.hasBOM ? "UTF-8 with BOM" : "UTF-8", eol: d.crlf ? "CRLF" : "LF")
    }

    func emitStatus() { onStatus?(statusInfo()) }

    /// Click on the language or LSP item: which server this file uses, where its binary lives, and what to do about it.
    func lspMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        func info(_ s: String) { let i = NSMenuItem(title: s, action: nil, keyEquivalent: ""); i.isEnabled = false; m.addItem(i) }
        guard let d = current else { return m }
        let hub = LSPHub.shared, home = NSHomeDirectory()
        func short(_ p: String) -> String { p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p }
        if let cmd = d.server?.cmd {
            if d.large { info("\(cmd): off, the file is over \(Doc.largeBytes >> 20) MB") }
            else if d.readOnlyReason != nil { info("\(cmd): off, the file is read-only") }
            else {
                switch hub.status(for: d) {
                case .restricted?: info("\(cmd): not started, this folder is not trusted")
                case nil: info("\(cmd): not started")
                case .server(let s)?:
                    let word = switch s { case .ready: "running"; case .starting: "starting"; case .notFound: "not found on PATH"; case .crashed: "crashed" }
                    info("\(cmd): \(word)" + (hub.version(for: cmd, at: d.url).map { " (\($0))" } ?? ""))
                    if s == .crashed, let why = hub.failure(for: cmd, at: d.url) { info(why.count > 90 ? String(why.prefix(90)) + "…" : why) }
                    if let exe = hub.exe(for: cmd, at: d.url) ?? hub.find(cmd) {
                        info("Binary: " + short(exe))
                        let real = URL(fileURLWithPath: exe).resolvingSymlinksInPath().path
                        if real != exe { info("Links to: " + short(real)) }
                        if let root = hub.folder(for: d.url) ?? hub.root { info("Workspace: " + short(root.path)) }
                        m.addItem(.separator())
                        m.addItem(ActionItem("Copy Binary Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(exe, forType: .string) })
                        m.addItem(ActionItem("Restart \(cmd)") { [weak self] in self?.restartServer(cmd) })
                    }
                }
            }
        } else {
            info("No language server for \(d.langName)")
        }
        m.addItem(.separator())
        let pick = NSMenu()
        let auto = Lang(d.url)
        let a = ActionItem("Auto Detect (\(auto.map(languageName) ?? "Plain Text"))") { [weak self, weak d] in if let d { self?.setLanguage(d, auto) } }
        pick.addItem(a)
        pick.addItem(.separator())
        for l in [Lang?.none] + Lang.allCases.map(Optional.some) {
            let i = ActionItem(l.map(languageName) ?? "Plain Text") { [weak self, weak d] in if let d { self?.setLanguage(d, l) } }
            i.state = d.lang == l ? .on : .off
            pick.addItem(i)
        }
        let langItem = NSMenuItem(title: "Change Language", action: nil, keyEquivalent: "")
        langItem.submenu = pick
        m.addItem(langItem)
        m.addItem(ActionItem("Language Servers…") { [weak self] in self?.onShowServers() })
        return m
    }

    /// Caret to a line and a column as the status bar counts it (a tab is its width); both 1-based and clamped.
    func goTo(line: Int, column: Int) {
        guard let d = current else { return }
        whenLoaded(d) { [weak d] in
            guard let d else { return }
            let starts = d.starts, ns = d.ns, i = min(max(line - 1, 0), starts.count - 1)
            let end = i + 1 < starts.count ? starts[i + 1] : ns.length
            var at = starts[i], col = 0
            while at < end, col < column - 1, ns.character(at: at) != 10, ns.character(at: at) != 13 {
                col = ns.character(at: at) == 9 ? col + Prefs.tabSize - col % Prefs.tabSize : col + 1
                at += 1
            }
            let r = NSRange(location: at, length: 0)
            d.textView.setSelectedRange(r)
            d.textView.scrollRangeToVisible(r)
            d.textView.window?.makeFirstResponder(d.textView)
        }
    }

    /// Whole-file rewrites (line endings, indentation) need a doc we may edit as a whole; same rule as Replace.
    private func rewrite(_ d: Doc, _ text: String, flag: @escaping (Doc) -> Void, undoFlag: @escaping (Doc) -> Void) {
        let p = d.position(d.textView.selectedRange().location)
        // registered before the text edit so undo runs it after the text is back (applyFont looks at the text)
        func undoable(_ set: @escaping (Doc) -> Void, _ back: @escaping (Doc) -> Void) {
            d.undo.registerUndo(withTarget: d) { [weak self] d in set(d); d.applyFont(); self?.emitStatus(); undoable(back, set) }
        }
        undoable(undoFlag, flag)
        d.textView.insertText(text, replacementRange: NSRange(location: 0, length: d.ns.length)) // one edit, one undo step
        flag(d)
        let starts = d.starts, line = min(p["line"] ?? 0, starts.count - 1)
        let end = line + 1 < starts.count ? starts[line + 1] : d.ns.length
        let at = min(starts[line] + (p["character"] ?? 0), end) // same line, column clamped
        d.textView.setSelectedRange(NSRange(location: at, length: 0))
        d.textView.scrollRangeToVisible(NSRange(location: at, length: 0))
        d.applyFont()
        emitStatus()
    }

    /// Convert every line break to LF or CRLF; later typing and pasting follow.
    func setLineEndings(_ d: Doc, crlf: Bool) {
        guard d.loaded, !d.large, d.readOnlyReason == nil, d.crlf != crlf || (d.ns as String).contains(crlf ? "\n" : "\r\n") else { return }
        let lf = (d.ns as String).replacingOccurrences(of: "\r\n", with: "\n")
        let was = d.crlf
        d.crlf = crlf // insertText turns the \n into the new ending
        rewrite(d, lf, flag: { $0.crlf = crlf }, undoFlag: { $0.crlf = was })
    }

    /// Leading whitespace of every line as tabs (plus spaces past the last tab stop) or as spaces, by tab size columns.
    func convertIndentation(_ d: Doc, toTabs: Bool) {
        guard d.loaded, !d.large, d.readOnlyReason == nil else { return }
        let ns = d.ns, tab = Prefs.tabSize
        var out = "", i = 0
        while i < ns.length {
            let r = ns.lineRange(for: NSRange(location: i, length: 0))
            var j = r.location
            while j < NSMaxRange(r), ns.character(at: j) == 32 || ns.character(at: j) == 9 { j += 1 }
            let cols = Indent.column(ns, from: r.location, to: j, tab: tab)
            out += toTabs ? String(repeating: "\t", count: cols / tab) + String(repeating: " ", count: cols % tab) : String(repeating: " ", count: cols)
            out += ns.substring(with: NSRange(location: j, length: NSMaxRange(r) - j))
            i = NSMaxRange(r)
        }
        let was = d.indentOverride, now = (tabs: toTabs, step: d.indentStep)
        let changed = out != ns as String
        if changed { rewrite(d, out, flag: { $0.indentOverride = now }, undoFlag: { $0.indentOverride = was }) }
        else { setIndent(d, tabs: toTabs, step: d.indentStep) }
    }

    /// This file only: indent with tabs or with step spaces. nil: back to detection and settings.
    func setIndent(_ d: Doc, tabs: Bool?, step: Int = 4) {
        d.indentOverride = tabs.map { ($0, step) }
        d.applyFont()
        emitStatus()
    }

    /// Change how this file is colored and which server it gets. nil: plain text.
    func setLanguage(_ d: Doc, _ l: Lang?) {
        guard d.lang != l else { return }
        LSPHub.shared.closed(d)
        d.lsp = nil
        diagnostics(d.url, [])
        d.tokens = []
        d.lang = l
        d.syntax.reset()
        if let lm = d.textView.layoutManager { lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: d.ns.length)) }
        d.painted = NSRange(location: 0, length: 0)
        d.applyFont() // the language's default indent
        if d.hasGrammar { d.startSyntax { [weak self, weak d] in if let self, let d { self.paint(d) } } } else { paint(d) }
        if d.loaded && !d.large && d.readOnlyReason == nil && !Bench.active { LSPHub.shared.attach(d) }
        emitStatus()
    }

    func indentMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        guard let d = current else { return m }
        let editable = d.loaded && !d.large && d.readOnlyReason == nil
        func add(_ t: String, on: Bool = false, enabled: Bool = true, _ f: @escaping () -> Void) {
            let i = ActionItem(t, f); i.state = on ? .on : .off; i.isEnabled = enabled; m.addItem(i)
        }
        add("Indent Using Tabs", on: d.usesTabs) { [weak self] in self?.setIndent(d, tabs: true, step: d.indentStep) }
        for n in [2, 4, 8] { add("Indent Using \(n) Spaces", on: !d.usesTabs && d.indentStep == n) { [weak self] in self?.setIndent(d, tabs: false, step: n) } }
        add("Detect Indentation from Content", on: d.indentOverride == nil) { [weak self] in self?.setIndent(d, tabs: nil) }
        m.addItem(.separator())
        for n in [2, 4, 8] { add("Tab Display Size: \(n)", on: Prefs.tabSize == n) { [weak self] in Prefs.tabSize = n; self?.applyFont() } }
        m.addItem(.separator())
        add("Convert Indentation to Tabs", enabled: editable) { [weak self] in self?.convertIndentation(d, toTabs: true) }
        add("Convert Indentation to Spaces", enabled: editable) { [weak self] in self?.convertIndentation(d, toTabs: false) }
        return m
    }

    func eolMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        guard let d = current else { return m }
        let editable = d.loaded && !d.large && d.readOnlyReason == nil
        for (t, crlf) in [("LF (macOS, Linux)", false), ("CRLF (Windows)", true)] {
            let i = ActionItem(t) { [weak self] in self?.setLineEndings(d, crlf: crlf) }
            i.state = d.crlf == crlf ? .on : .off
            i.isEnabled = editable
            m.addItem(i)
        }
        return m
    }

    /// servers.json changed: docs whose server is now a different one move to it.
    func userServersChanged() {
        for d in docs where d.loaded && !d.large && d.readOnlyReason == nil {
            guard d.lsp == nil || d.lsp !== d.server.flatMap({ LSPHub.shared.client($0.cmd, for: d.url) }) else { continue }
            LSPHub.shared.closed(d)
            d.lsp = nil
            diagnostics(d.url, [])
            LSPHub.shared.attach(d)
        }
        emitStatus()
    }

    /// Fresh server process for every open doc that uses cmd.
    func restartServer(_ cmd: String) {
        let running = LSPHub.shared.clients(of: cmd) // every folder's
        let users = docs.filter { d in d.server?.cmd == cmd || running.contains { $0 === d.lsp } }
        users.forEach { LSPHub.shared.closed($0) } // a doc may sit on another server (the pick changed): close it there
        LSPHub.shared.restart(cmd, files: users.map(\.url))
        for d in users {
            d.lsp = nil
            diagnostics(d.url, [])
            if !d.large && d.readOnlyReason == nil { LSPHub.shared.attach(d) }
        }
        emitStatus()
    }

    func docShown(_ d: Doc) {
        emitStatus()
        findBar.replaceEnabled = canReplace
        if !findBar.isHidden { runFind() }
    }

    func selectionChanged(_ d: Doc) {
        (d.textView as? EditorTextView)?.updateBracketMatch()
        guard d === current else { return }
        emitStatus()
        if ui.sig != nil { requestSignature(d) } // closes once the caret leaves the call
        if ui.list != nil { refilterCompletion(d) }
    }

    func textChanged(_ d: Doc) {
        closeHover()
        if ui.list != nil {
            if ui.incomplete { triggerCompletion() } else { refilterCompletion(d) }
        } else if NSApp?.currentEvent?.type == .keyDown, !d.large, d.lsp != nil {
            let caret = d.textView.selectedRange().location
            if caret > 0, d.ns.character(at: caret - 1) == 46 { triggerCompletion(trigger: ".") }
            else if caret > 1, d.lang == .rust, d.ns.character(at: caret - 1) == 58, d.ns.character(at: caret - 2) == 58 { triggerCompletion(trigger: ":") }
        }
        if NSApp?.currentEvent?.type == .keyDown, !d.large { signatureAfterEdit(d) }
        if !findBar.isHidden {
            ui.findWork?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.runFind() }
            ui.findWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: w)
        }
    }

    func closePopups() { closeHover(); closeCompletion(); closeSignature() }

    // MARK: diagnostics

    private func diagnostics(_ url: URL, _ list: [LSPDiagnostic]) {
        problems[url] = list.isEmpty ? nil : list
        guard let d = docs.first(where: { sameFile($0.url, url) }) else { return }
        applyDiagnostics(d, list)
        if d === current { emitStatus() }
    }

    func applyDiagnostics(_ d: Doc, _ list: [LSPDiagnostic]) {
        guard d.loaded, let lm = d.textView.layoutManager else { return }
        let len = d.ns.length
        lm.removeTemporaryAttribute(.lideDiag, forCharacterRange: NSRange(location: 0, length: len))
        for dg in list.sorted(by: { $0.severity > $1.severity }) { // errors last, so they win where ranges overlap
            var r = d.nsRange(dg.range)
            if r.length == 0 { // empty range: the word starting there, else one character
                var e = r.location
                while d.isWordChar(at: e) { e += 1 }
                r = e > r.location ? NSRange(location: r.location, length: e - r.location) : NSRange(location: min(r.location, max(len - 1, 0)), length: min(1, len))
            }
            r = NSIntersectionRange(r, NSRange(location: 0, length: len))
            guard r.length > 0 else { continue }
            lm.addTemporaryAttribute(.lideDiag, value: DiagMark(dg.severity, dg.message), forCharacterRange: r)
        }
        d.diagCounts = (list.filter { $0.severity == 1 }.count, list.filter { $0.severity == 2 }.count)
        d.textView.needsDisplay = true
        d.gutter?.needsDisplay = true
    }

    // MARK: find

    func finder(_ tag: Int) {
        switch tag {
        case 2: findNext()
        case 3: findPrevious()
        case 7: // use selection for find
            if let d = current { let s = d.textView.selectedRange(); if s.length > 0 { findBar.set(query: d.ns.substring(with: s)); if !findBar.isHidden { runFind() } } }
        case 12: showFind(replace: true)
        default: showFind()
        }
    }

    /// Replace needs a doc we may edit as a whole: loaded, not over 8 MB, not read-only.
    var canReplace: Bool {
        guard let d = current else { return false }
        return d.loaded && !d.large && d.readOnlyReason == nil && d.textView.isEditable
    }

    func showFind(replace: Bool = false) {
        guard let d = current else { return }
        if replace { findBar.showsReplace = true } else if findBar.isHidden { findBar.showsReplace = false } // plain Cmd-F after a replace session: find only
        findBar.replaceEnabled = canReplace
        findHeight.constant = Style.findH * (findBar.showsReplace ? 2 : 1)
        if findBar.isHidden { findBar.isHidden = false }
        let sel = d.textView.selectedRange()
        if sel.length > 0, sel.length < 200 {
            let s = d.ns.substring(with: sel)
            if !s.contains("\n") { findBar.set(query: s) }
        }
        findBar.focus()
        runFind()
    }

    func closeFind() {
        guard !findBar.isHidden else { return }
        ui.findToken += 1
        if let d = current { clearMatchMarks(d) }
        ui.matches = []
        findBar.isHidden = true
        findHeight.constant = 0
        if let d = current { d.textView.window?.makeFirstResponder(d.textView) }
    }

    private func clearMatchMarks(_ d: Doc) {
        let r = NSIntersectionRange(ui.findPainted, NSRange(location: 0, length: d.ns.length))
        if r.length > 0 { d.textView.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: r) }
        ui.findPainted = NSRange(location: 0, length: 0)
    }

    func runFind() {
        guard let d = current else { return }
        ui.findToken += 1
        let token = ui.findToken, opts = findBar.options
        clearMatchMarks(d)
        ui.matches = []
        guard FindEngine.regex(opts) != nil, !d.large else { updateFindCount(); return } // large files: no list, next/previous search a window
        let snap = d.ns.copy() as! NSString, mark = d.edits
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak d] in
            let found = FindEngine.matches(snap, opts) ?? []
            DispatchQueue.main.async {
                guard let self, let d, token == self.ui.findToken, d.edits == mark else { return }
                self.ui.matches = found
                self.paintMatches(d)
                self.updateFindCount()
            }
        }
    }

    /// Match highlights (search match color, temporary attributes) for the lines in view and a margin.
    func paintMatches(_ d: Doc) {
        guard !findBar.isHidden, let lm = d.textView.layoutManager else { return }
        clearMatchMarks(d)
        let len = d.ns.length, v = d.visibleChars
        let win = NSIntersectionRange(NSRange(location: max(0, v.location - 5000), length: v.length + 10_000), NSRange(location: 0, length: len))
        var lo = 0, hi = ui.matches.count // first match that ends at or after win start
        while lo < hi { let m = (lo + hi) / 2; if NSMaxRange(ui.matches[m]) < win.location { lo = m + 1 } else { hi = m } }
        let color = Style.pal(d.textView.effectiveAppearance).searchMatch
        var i = lo
        while i < ui.matches.count, ui.matches[i].location < NSMaxRange(win) {
            lm.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: ui.matches[i])
            i += 1
        }
        ui.findPainted = win
    }

    private func updateFindCount() {
        guard let d = current else { return }
        let sel = d.textView.selectedRange()
        let idx = ui.matches.firstIndex { $0.location >= sel.location } ?? max(ui.matches.count - 1, 0)
        findBar.setCount(current: min(idx + 1, ui.matches.count), total: ui.matches.count)
    }

    /// Text a match turns into: the replacement as typed, or with $1 style groups in regex mode.
    private func replacementText(_ re: NSRegularExpression, _ m: NSTextCheckingResult, _ s: String) -> String {
        let t = findBar.replacement
        return re.replacementString(for: m, in: s, offset: 0, template: findBar.options.regex ? t : NSRegularExpression.escapedTemplate(for: t))
    }

    /// If the selection is a match, replace it; then select the next match (wrapping). Goes through insertText: one normal edit.
    func replaceCurrent() {
        guard canReplace, let d = current, let re = FindEngine.regex(findBar.options) else { return }
        let sel = d.textView.selectedRange(), s = d.ns as String
        var from = sel.location, replaced = false
        let emptyPicked = sel.length == 0 && ui.emptyHit.map { $0.range == sel && $0.edits == d.edits } == true
        ui.emptyHit = nil
        if sel.length > 0 || emptyPicked, let m = re.firstMatch(in: s, options: [.anchored, .withTransparentBounds, .withoutAnchoringBounds], range: sel), m.range == sel {
            let rep = replacementText(re, m, s)
            d.textView.insertText(rep, replacementRange: sel)
            from = sel.location + (rep as NSString).length
            replaced = true
        }
        let ns = d.ns, str = ns as String
        func first(_ r: NSRange) -> NSRange? {
            var hit: NSRange?
            re.enumerateMatches(in: str, options: [.withTransparentBounds, .withoutAnchoringBounds], range: r) { m, _, stop in
                guard let m else { return }
                if replaced && m.range.length == 0 && m.range.location == from { return } // $ or \b right after what we inserted: move on
                hit = m.range; stop.pointee = true
            }
            return hit
        }
        from = min(from, ns.length)
        guard let t = first(NSRange(location: from, length: ns.length - from)) ?? first(NSRange(location: 0, length: ns.length)) else { findBar.setCount(current: 0, total: 0); return }
        if t.length == 0 { ui.emptyHit = (t, d.edits) }
        d.textView.setSelectedRange(t)
        d.textView.scrollRangeToVisible(t)
        d.textView.showFindIndicator(for: t)
    }

    /// Every match at once, as ONE edit from the first match to the last: one undo step, one change for LSP and tree-sitter.
    /// The new text is built off main on a snapshot (a regex can be slow); it is applied only if the doc did not change meanwhile.
    func replaceAll(done: ((Int) -> Void)? = nil) {
        guard canReplace, !ui.replacing, let d = current, let re = FindEngine.regex(findBar.options) else { done?(0); return }
        ui.replacing = true
        let snap = d.ns.copy() as! NSString, mark = d.edits
        let t = findBar.replacement, template = findBar.options.regex ? t : NSRegularExpression.escapedTemplate(for: t)
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak d] in
            let s = snap as String
            var out = "", n = 0, start = 0, end = 0
            re.enumerateMatches(in: s, options: [], range: NSRange(location: 0, length: snap.length)) { m, _, _ in
                guard let m else { return } // zero-length matches count too (^ -> "> "), as in stringByReplacingMatches
                if n == 0 { start = m.range.location; end = start }
                out += snap.substring(with: NSRange(location: end, length: m.range.location - end)) + re.replacementString(for: m, in: s, offset: 0, template: template)
                end = NSMaxRange(m.range)
                n += 1
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.ui.replacing = false
                guard let d else { done?(0); return }
                guard d.edits == mark else { alert("\(d.url.lastPathComponent) changed while Replace All was running. Nothing was replaced; run it again."); done?(0); return }
                if n > 0 {
                    d.textView.insertText(out, replacementRange: NSRange(location: start, length: end - start))
                    d.textView.setSelectedRange(NSRange(location: start, length: 0))
                    d.textView.scrollRangeToVisible(NSRange(location: start, length: 0))
                }
                done?(n)
            }
        }
    }

    func findNext() { step(forward: true) }
    func findPrevious() { step(forward: false) }

    private func step(forward: Bool) {
        guard let d = current else { return }
        if findBar.isHidden { showFind(); return }
        let sel = d.textView.selectedRange()
        var target: NSRange?
        if !ui.matches.isEmpty {
            target = forward ? (ui.matches.first { $0.location >= NSMaxRange(sel) } ?? ui.matches.first)
                             : (ui.matches.last { NSMaxRange($0) <= sel.location } ?? ui.matches.last)
        } else if let re = FindEngine.regex(findBar.options) { // no list yet (still searching) or a large file: look in a window around the caret
            // on a background copy of the window; the selection moves when it answers
            let len = d.ns.length, span = 8 << 20, margin = 256
            let from = min(NSMaxRange(sel), len)
            let range = forward ? NSRange(location: from, length: min(span, len - from))
                                : NSRange(location: max(0, sel.location - span), length: min(span, sel.location))
            // copy a little context on each side so ^, $, \b and lookarounds see the real neighbors, not the cut
            let lo = max(0, range.location - margin), outer = NSRange(location: lo, length: min(len, NSMaxRange(range) + margin) - lo)
            let snap = d.ns.substring(with: outer) as NSString, mark = d.edits
            let inner = NSRange(location: range.location - lo, length: range.length)
            ui.stepToken += 1
            let token = ui.stepToken
            DispatchQueue.global(qos: .userInitiated).async { [weak self, weak d] in
                let ms = re.matches(in: snap as String, options: [.withTransparentBounds, .withoutAnchoringBounds], range: inner).map(\.range).filter { $0.length > 0 }
                let hit = (forward ? ms.first : ms.last).map { NSRange(location: $0.location + lo, length: $0.length) }
                DispatchQueue.main.async {
                    guard let self, let d, token == self.ui.stepToken, d.edits == mark, d === self.current else { return }
                    if let t = hit { self.jumpToMatch(d, t) } else { self.findBar.setCount(current: 0, total: 0) } // nothing in the 8 MB around the caret

                }
            }
            return
        }
        guard let t = target else { return }
        jumpToMatch(d, t)
    }

    private func jumpToMatch(_ d: Doc, _ t: NSRange) {
        d.textView.setSelectedRange(t)
        d.textView.scrollRangeToVisible(t)
        d.textView.showFindIndicator(for: t)
        updateFindCount()
        paintMatches(d)
    }

    // MARK: definition

    func goToDefinition() { goToDefinition(at: nil) }

    func goToDefinition(at index: Int?) {
        guard let d = current, d.loaded, !d.large, d.readOnlyReason == nil, let c = d.lsp else { return }
        let p = d.position(min(index ?? d.textView.selectedRange().location, d.ns.length))
        let ver = d.version
        c.definition(url: d.url, line: p["line"] ?? 0, col: p["character"] ?? 0) { [weak self, weak d] locs in
            guard let self, let d, self.current === d, d.version == ver, let t = locs.first else { return }
            self.jump(to: t)
        }
    }

    func jump(to loc: LSPLocation) {
        if let d = docs.first(where: { sameFile($0.url, loc.url) }) { show(d) } else { open(loc.url) }
        guard let d = docs.first(where: { sameFile($0.url, loc.url) }) else { return }
        whenLoaded(d) { [weak d] in
            guard let d else { return }
            let r = d.nsRange(loc.range)
            d.textView.setSelectedRange(r)
            d.textView.scrollRangeToVisible(r)
            if r.length > 0 { d.textView.showFindIndicator(for: r) }
            d.textView.window?.makeFirstResponder(d.textView)
        }
    }

    // MARK: hover

    func hoverMoved(_ i: Int?) {
        closeHover()
        guard let i else { return }
        ui.hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in self?.showHover(at: i) }
    }

    func showHover() { showHover(at: current?.textView.selectedRange().location) }

    func showHover(at index: Int?) {
        guard let d = current, let index, d.loaded, !d.large, d.readOnlyReason == nil, index <= d.ns.length else { return }
        ui.hoverToken += 1
        let token = ui.hoverToken, ver = d.version
        let diag = d.diagMark(at: index)?.message
        let p = d.position(index)
        let finish = { [weak self, weak d] (text: String?) in
            guard let self, let d, token == self.ui.hoverToken, self.current === d, d.version == ver else { return }
            let parts = [diag, text].compactMap { $0 }.filter { !$0.isEmpty }
            if !parts.isEmpty { self.presentHover(parts.joined(separator: "\n\n"), at: index, d) }
        }
        if let c = d.lsp { c.hover(url: d.url, line: p["line"] ?? 0, col: p["character"] ?? 0) { finish($0) } } else { finish(nil) }
    }

    func presentHover(_ text: String, at i: Int, _ d: Doc) {
        let pop = HoverPopover(frame: .zero)
        pop.set(text)
        place(pop, below: d.caretRect(i), in: d)
        ui.hover = pop
        ui.hoverText = text
    }

    func closeHover() {
        ui.hoverTimer?.invalidate()
        ui.hoverTimer = nil
        ui.hoverToken += 1
        ui.hover?.removeFromSuperview()
        ui.hover = nil
        ui.hoverText = nil
    }

    /// Under the caret box, or above it when there is no room; always inside the editor area.
    private func place(_ pop: NSView, below caret: NSRect, in d: Doc) {
        let r = view.convert(caret, from: d.textView)
        var y = r.minY - pop.frame.height - 2
        if y < 4 { y = min(r.maxY + 2, max(view.bounds.height - pop.frame.height - 4, 4)) }
        let x = min(max(r.minX, 4), max(view.bounds.width - pop.frame.width - 4, 4))
        pop.frame.origin = NSPoint(x: x, y: y)
        view.addSubview(pop, positioned: .above, relativeTo: nil)
    }

    // MARK: completion

    func triggerCompletion() { triggerCompletion(trigger: nil) }

    func triggerCompletion(trigger: String?) {
        guard let d = current, d.loaded, !d.large, d.readOnlyReason == nil, let c = d.lsp else { return }
        let caret = d.textView.selectedRange().location
        let ws = d.wordStart(caret), p = d.position(caret)
        ui.compToken += 1
        let token = ui.compToken
        c.completion(url: d.url, line: p["line"] ?? 0, col: p["character"] ?? 0, trigger: trigger) { [weak self, weak d] list in
            guard let self, let d, token == self.ui.compToken, self.current === d else { return }
            self.ui.items = list.items
            self.ui.incomplete = list.isIncomplete
            self.ui.wordStart = ws
            self.refilterCompletion(d)
        }
    }

    func refilterCompletion(_ d: Doc) {
        let caret = d.textView.selectedRange().location
        guard caret >= ui.wordStart, caret <= d.ns.length, d.textView.selectedRange().length == 0 else { closeCompletion(); return }
        let prefix = d.ns.substring(with: NSRange(location: ui.wordStart, length: caret - ui.wordStart))
        guard (ui.wordStart..<caret).allSatisfy({ d.isWordChar(at: $0) }) else { closeCompletion(); return }
        ui.shown = completionFilter(ui.items, prefix: prefix)
        guard !ui.shown.isEmpty else { closeCompletion(); return }
        let pal = Style.pal(d.textView.effectiveAppearance)
        let rows = ui.shown.map { ListRow(title: $0.label, hint: $0.detail ?? "", dot: pal.color(for: Self.kindCapture($0.kind))) }
        let list: CompletionList
        if let l = ui.list { list = l } else {
            list = CompletionList(frame: .zero)
            list.onPick = { [weak self] i in self?.acceptCompletion(i) }
            ui.list = list
        }
        list.set(rows)
        place(list, below: d.caretRect(ui.wordStart), in: d)
    }

    static func kindCapture(_ k: Int) -> String {
        switch k {
        case 2, 3, 4: "function"
        case 5, 10: "property"
        case 7, 8, 9, 13, 22, 25: "type"
        case 14: "keyword"
        case 15: "string"
        case 20, 21: "constant"
        default: "variable"
        }
    }

    func acceptCompletion(_ i: Int) {
        guard let d = current, i >= 0, i < ui.shown.count else { return }
        let it = ui.shown[i]
        let caret = d.textView.selectedRange().location
        var r = NSRange(location: ui.wordStart, length: max(0, caret - ui.wordStart))
        var text = it.insertText
        if let e = it.edit {
            r = d.nsRange(e.range); text = e.newText
            // the server's range is from when the list was asked; the user typed on since: take the typed letters too (same line only)
            let end = NSMaxRange(r)
            if caret > end, caret <= d.ns.length, !d.ns.substring(with: NSRange(location: end, length: caret - end)).contains("\n") { r.length = caret - r.location }
        }
        closeCompletion()
        r = NSIntersectionRange(r, NSRange(location: 0, length: d.ns.length))
        d.textView.insertText(stripSnippet(text), replacementRange: r)
    }

    func closeCompletion() {
        ui.compToken += 1
        ui.list?.removeFromSuperview()
        ui.list = nil
        ui.items = []
        ui.shown = []
    }

    // MARK: keys

    /// Returns true when the key was ours. Completion takes up/down/Tab/Enter/Esc only while its list is open.
    func handleKey(_ e: NSEvent, _ d: Doc) -> Bool {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let ctrl = flags.contains(.control), opt = flags.contains(.option), cmd = flags.contains(.command)
        switch e.keyCode {
        case 53: // Esc; Opt-Esc asks for completion (Ctrl-Space is often taken by input switching)
            if opt { triggerCompletion(); return true }
            if ui.list != nil { closeCompletion(); return true }
            if ui.hover != nil { closeHover(); return true }
            if ui.sig != nil { closeSignature(); return true }
            if (d.textView as? EditorTextView)?.collapseSelections() == true { return true }
            if !findBar.isHidden { closeFind(); return true }
            return false
        case 49 where ctrl && !cmd: triggerCompletion(); return true
        case 111: goToDefinition(); return true // F12
        case 2 where ctrl && opt: goToDefinition(); return true // Ctrl-Opt-D
        case 126 where ui.list != nil: ui.list?.move(-1); return true
        case 125 where ui.list != nil: ui.list?.move(1); return true
        case 48 where ui.list != nil, 36 where ui.list != nil, 76 where ui.list != nil: ui.list?.pick(); return true
        default: return false
        }
    }
}

// MARK: disk: open and save safety

/// Size and mtime of a file, to notice that it changed under us.
struct DiskStamp: Equatable {
    var sec: Int, nsec: Int, size: Int, mode: mode_t
    init(_ st: stat) { sec = Int(st.st_mtimespec.tv_sec); nsec = Int(st.st_mtimespec.tv_nsec); size = Int(st.st_size); mode = st.st_mode }
    func changed(from o: DiskStamp) -> Bool { sec != o.sec || nsec != o.nsec || size != o.size }
}

enum DiskWrite {
    enum OpenError: Error {
        case cannotOpen(String), notRegular, tooBig(Int)
        func message(_ name: String) -> String {
            switch self {
            case .cannotOpen(let why): "Can't open \(name): \(why)."
            case .notRegular: "\(name) is not a regular file (a folder, pipe or device), so lide does not open it."
            case .tooBig(let n): "\(name) is \(n >> 20) MB. lide opens files up to \(Doc.maxFile >> 20) MB."
            }
        }
    }

    static func stamp(_ path: String) -> DiskStamp? {
        var st = stat()
        return stat(path, &st) == 0 ? DiskStamp(st) : nil
    }

    /// Resolve symlinks, open without blocking (a FIFO must not hang us), and require a regular file by asking the open handle.
    static func openRegular(_ url: URL) -> Result<(FileHandle, DiskStamp), OpenError> {
        let fd = Darwin.open(url.resolvingSymlinksInPath().path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(.cannotOpen(String(cString: strerror(errno)))) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { Darwin.close(fd); return .failure(.notRegular) }
        guard Int(st.st_size) <= Doc.maxFile else { Darwin.close(fd); return .failure(.tooBig(Int(st.st_size))) }
        return .success((FileHandle(fileDescriptor: fd, closeOnDealloc: true), DiskStamp(st)))
    }

    /// Tests set this to answer "overwrite?"; with only alertSink set the message is reported and the answer is no.
    static var confirmHook: ((String) -> Bool)?

    static func confirm(_ message: String) -> Bool {
        if let h = confirmHook { return h(message) }
        if alertSink != nil { alert(message); return false }
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Overwrite")
        return a.runModal() == .alertSecondButtonReturn
    }

    /// Temp file next to the target (private until complete), same permission bits as the file it replaces, then rename.
    /// ponytail: owner, ACLs and extended attributes of the old file are not carried over.
    static func writeAtomically(_ data: Data, to target: URL, mode: mode_t?) throws {
        let tmp = target.deletingLastPathComponent().path + "/." + target.lastPathComponent + ".lide-\(getpid())"
        let fd = Darwin.open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))]) }
        func fail() -> NSError {
            let e = errno
            Darwin.close(fd)
            unlink(tmp)
            return NSError(domain: NSPOSIXErrorDomain, code: Int(e), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(e))])
        }
        var off = 0
        while off < data.count {
            let n = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + off, data.count - off) }
            if n < 0 { if errno == EINTR { continue }; throw fail() }
            off += n
        }
        guard fsync(fd) == 0, fchmod(fd, (mode ?? 0o644) & 0o7777) == 0 else { throw fail() }
        Darwin.close(fd)
        guard rename(tmp, target.path) == 0 else {
            let e = errno
            unlink(tmp)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(e), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(e))])
        }
    }
}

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
    hub.reset(root: src.deletingLastPathComponent())
    LSPHub.trustForThisRun(src.deletingLastPathComponent()) // a headless flag the user started: trusted until the process ends, not saved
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

// MARK: self-test

func editorUISelfTest() {
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    // diagnostic marks are temporary attributes and move with edits
    let doc = Doc(url: URL(fileURLWithPath: "/tmp/ui.go"), text: "package x\n\nvar a = 1\nvar b = 2\n")
    let target = doc.ns.range(of: "b")
    doc.textView.layoutManager!.addTemporaryAttribute(.lideDiag, value: DiagMark(1, "m"), forCharacterRange: target)
    doc.textView.textStorage!.replaceCharacters(in: NSRange(location: 0, length: 0), with: "// c\n")
    precondition(doc.diagMark(at: target.location + 5)?.message == "m" && doc.diagMark(at: target.location) == nil, "squiggle follows an edit above it")
    precondition(doc.diagLines(in: NSRange(location: 0, length: doc.ns.length)) == [4: 1], "gutter line of the mark: \(doc.diagLines(in: NSRange(location: 0, length: doc.ns.length)))")
    // LSP positions: UTF-16 columns, clamped to the line
    let u16 = Doc(url: URL(fileURLWithPath: "/tmp/u.go"), text: "a\u{1F600}b\nxyz")
    precondition(u16.nsRange(LSPRange(start: LSPPosition(line: 0, col: 1), end: LSPPosition(line: 0, col: 3))) == NSRange(location: 1, length: 2), "emoji is two columns")
    precondition(u16.offset(line: 0, col: 99) == 4 && u16.offset(line: 9, col: 1) == 6 && u16.offset(line: 1, col: 2) == 7, "clamped positions")
    // find options
    let text = "Foo foo food\nfoo" as NSString
    func count(_ q: String, case c: Bool = false, word: Bool = false, re: Bool = false) -> Int? {
        FindEngine.matches(text, FindOptions(query: q, matchCase: c, wholeWord: word, regex: re))?.count
    }
    precondition(count("foo") == 4 && count("foo", case: true) == 3 && count("foo", word: true) == 3 && count("fo+d", re: true) == 1, "find options")
    precondition(count("(", re: true) == nil && count("") == nil && count("a.c") == 0, "bad regex, empty query, literal dot")
    // completion list
    func item(_ l: String) -> LSPCompletionItem { LSPCompletionItem(label: l, kind: 3, detail: nil, insertText: l, edit: nil, sortText: l) }
    precondition(completionFilter([item("Print"), item("fmt"), item("sprint")], prefix: "pri").map(\.label) == ["Print", "sprint"], "starts-with first")
    precondition(stripSnippet("foo(${1:a}, ${2:b})$0") == "foo(a, b)" && stripSnippet("plain") == "plain", "snippets")
    // the editor area: keys, find routing, status, tabs
    Bench.active = true
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-ui-\(getpid()).txt")
    try? "foo bar foo\n".write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }
    let area = EditorArea()
    var status: StatusInfo?
    area.onStatus = { status = $0 }
    area.open(url)
    let d = area.current!, tv = d.textView
    precondition(area.tabBar.tabs.count == 1 && area.tabBar.active == 0 && area.tabBar.tabs[0].title == url.lastPathComponent, "tab shown")
    tv.setSelectedRange(NSRange(location: 6, length: 0))
    precondition(status?.line == 1 && status?.col == 7 && status?.lang == "Plain Text", "status on selection: \(String(describing: status))")
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }
    for k: UInt16 in [48, 36, 125, 126, 53] { precondition(!area.handleKey(key(k), d), "key \(k) passes through while completion is closed") }
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    area.ui.items = [item("alpha"), item("alps"), item("beta")]
    area.ui.wordStart = 0
    area.refilterCompletion(d)
    precondition(area.ui.list != nil && area.ui.shown.count == 3, "list open")
    precondition(area.handleKey(key(125), d) && area.ui.list!.selected == 1 && area.handleKey(key(126), d) && area.ui.list!.selected == 0, "up/down move")
    precondition(area.handleKey(key(53), d) && area.ui.list == nil, "Esc closes the list")
    area.ui.items = [item("alpha"), item("alps")]
    area.refilterCompletion(d)
    precondition(area.handleKey(key(48), d) && area.ui.list == nil && d.ns.hasPrefix("alphafoo bar"), "Tab accepts: \(d.ns)")
    precondition(area.handleKey(key(49, .control), d) && area.handleKey(key(111), d), "Ctrl-Space and F12 are ours (no server: nothing happens)")
    let menu = NSMenuItem(title: "Find", action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: "")
    precondition((tv as! EditorTextView).validateUserInterfaceItem(menu), "Cmd-F menu items stay enabled")
    menu.tag = 1
    tv.performTextFinderAction(menu)
    precondition(!area.findBar.isHidden, "tag 1 shows the find bar")
    area.findBar.set(query: "foo")
    area.runFind()
    spin(5) { area.ui.matches.count == 2 }
    precondition(area.ui.matches.count == 2, "two matches")
    func press(_ tag: Int) { menu.tag = tag; tv.performTextFinderAction(menu) }
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    press(2); precondition(tv.selectedRange() == area.ui.matches[0], "next -> first")
    press(2); precondition(tv.selectedRange() == area.ui.matches[1], "next -> second")
    press(2); precondition(tv.selectedRange() == area.ui.matches[0], "next wraps")
    press(3); precondition(tv.selectedRange() == area.ui.matches[1], "previous wraps")
    precondition(area.handleKey(key(53), d) && area.findBar.isHidden, "Esc closes the find bar")
    // indent guides follow the appearance
    tv.appearance = NSAppearance(named: .aqua)
    precondition((tv as! EditorTextView).guideColor.usingColorSpace(.genericGray)!.whiteComponent < 0.5, "guides are dark on a light editor")
    tv.appearance = NSAppearance(named: .darkAqua)
    precondition((tv as! EditorTextView).guideColor.usingColorSpace(.genericGray)!.whiteComponent > 0.5, "guides are light on a dark editor")
    diskSelfTest()
    reviewSelfTest()
    replaceSelfTest()
    indentBlockSelfTest()
    statusBarSelfTest()
    statusActionsSelfTest()
    openSelfTest()
    editCommandsSelfTest()
    sessionSelfTest()
    homeSelfTest()
    treeActionsSelfTest()
    settingsSelfTest()
    serversSelfTest()
    lspFeaturesSelfTest()
    selectionSelfTest()
    replaceInFilesSelfTest()
    scrollSelfTest()
    viewerSelfTest()
    trustStatusSelfTest()
    print("editor ui selftest ok")
}

/// Open and save safety (MED-2, MED-3, save checks) and the hover text renderer.
func diskSelfTest() {
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    // hover: no fences, no backticks, code in mono, a divider attachment
    let md = "```go\nfunc f() int\n```\n---\nUse `f` for **speed**"
    let hv = HoverPopover.render(md, Style.oneDark, dividerWidth: 50)
    let hs = hv.string
    precondition(!hs.contains("`") && !hs.contains("**") && hs.hasPrefix("func f() int\n") && hs.hasSuffix("Use f for speed"), "hover text: \(hs.debugDescription)")
    precondition((hv.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.isFixedPitch == true, "code line is mono")
    precondition((hv.attribute(.font, at: hs.count - 1, effectiveRange: nil) as? NSFont)?.isFixedPitch == false, "prose is not mono")
    var att = false
    hv.enumerateAttribute(.attachment, in: NSRange(location: 0, length: hv.length)) { v, _, _ in if v != nil { att = true } }
    precondition(att, "--- becomes a divider")
    precondition(HoverPopover.render("plain text", Style.oneDark, dividerWidth: 5).string == "plain text", "plain stays plain")

    var alerts: [String] = []
    alertSink = { alerts.append($0) }
    let saveMax = Doc.maxFile
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-disk-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { alertSink = nil; DiskWrite.confirmHook = nil; Doc.maxFile = saveMax; try? FileManager.default.removeItem(at: dir) }
    let area = EditorArea()
    func file(_ name: String, _ s: String, mode: mode_t = 0o644) -> URL {
        let u = dir.appendingPathComponent(name)
        try? s.write(to: u, atomically: true, encoding: .utf8)
        chmod(u.path, mode)
        return u
    }
    func read(_ u: URL) -> String { (try? String(contentsOf: u, encoding: .utf8)) ?? "" }

    // MED-2: folders, pipes and over-size files are refused; nothing hangs
    area.open(dir)
    precondition(area.docs.isEmpty && alerts.last?.contains("not a regular file") == true, "folder refused: \(alerts)")
    let fifo = dir.appendingPathComponent("pipe")
    precondition(mkfifo(fifo.path, 0o600) == 0)
    area.open(fifo)
    precondition(area.docs.isEmpty && alerts.last?.contains("not a regular file") == true, "pipe refused without hanging")
    Doc.maxFile = 1 << 20
    area.open(file("big.txt", String(repeating: "x", count: 3 << 20)))
    precondition(area.docs.isEmpty && alerts.last?.contains("lide opens files up to") == true, "over the cap refused")
    Doc.maxFile = saveMax
    // MED-2: a file that grows past the cap while loading stops at the cap, read-only
    let grown = file("grown.txt", String(repeating: "line of text\n", count: 250_000))
    func streamed(_ u: URL, closeFirst: Bool) -> Doc {
        let fd = Darwin.open(u.path, O_RDONLY)
        let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let head = (try? fh.read(upToCount: Doc.firstChunk)) ?? Data()
        let end = Doc.cutEnd(head)
        let d = Doc(url: u, text: Doc.decode(Data(head.prefix(end))).text as String)
        if closeFirst { Darwin.close(fd) }
        d.stream(fh, carry: Data(head.suffix(from: head.startIndex + end)), readSoFar: head.count) { if !closeFirst { Darwin.close(fd) } }
        spin(20) { d.loaded }
        precondition(d.loaded, "stream finished")
        return d
    }
    Doc.maxFile = 1 << 20
    let capped = streamed(grown, closeFirst: false)
    Doc.maxFile = saveMax
    precondition(capped.readOnlyReason?.contains("larger than") == true && !capped.textView.isEditable && capped.ns.length <= (1 << 20), "stops at the cap: \(capped.ns.length) \(capped.readOnlyReason ?? "")")
    // MED-3: a read error ends the load read-only, never as an editable partial file
    let broken = streamed(grown, closeFirst: true)
    precondition(broken.readOnlyReason?.contains("read error") == true && !broken.textView.isEditable, "read error -> read-only")

    // save: through a symlink, keeping permission bits
    let real = file("real.txt", "hello\n", mode: 0o600)
    let link = dir.appendingPathComponent("link.txt")
    try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    area.open(link)
    let d = area.current!
    precondition(area.docs.count == 1 && d.ns as String == "hello\n" && d.onDisk != nil, "opened through the link")
    d.textView.insertText("A", replacementRange: NSRange(location: 0, length: 0))
    area.saveCurrent()
    var st = stat()
    precondition(lstat(link.path, &st) == 0 && st.st_mode & S_IFMT == S_IFLNK, "the symlink is still a symlink")
    precondition(read(real) == "Ahello\n" && stat(real.path, &st) == 0 && st.st_mode & 0o777 == 0o600, "saved through the link, mode 0600 kept")
    precondition(!d.dirty, "clean after save")
    // save: a file that changed on disk is never overwritten silently
    try? "other\n".write(to: real, atomically: true, encoding: .utf8)
    var tv = timeval(tv_sec: Int(Date().timeIntervalSince1970) + 30, tv_usec: 0)
    var tvs = [tv, tv]
    utimes(real.path, &tvs)
    tv.tv_sec += 1
    d.textView.insertText("B", replacementRange: NSRange(location: 0, length: 0))
    alerts = []
    area.saveCurrent()
    precondition(read(real) == "other\n" && d.dirty && alerts.last?.contains("changed on disk") == true, "refused, asked (alertSink path): \(alerts)")
    DiskWrite.confirmHook = { _ in false }
    area.saveCurrent()
    precondition(read(real) == "other\n" && d.dirty, "Cancel keeps the other file")
    DiskWrite.confirmHook = { _ in true }
    area.saveCurrent()
    precondition(read(real).hasPrefix("BA") && !d.dirty, "Overwrite writes")
    DiskWrite.confirmHook = nil
    // chmod after open (mtime unchanged): no "changed on disk" question, and the new mode is what survives the save
    let chm = file("chm.sh", "echo\n", mode: 0o644)
    area.open(chm)
    area.current!.textView.insertText("#", replacementRange: NSRange(location: 0, length: 0))
    chmod(chm.path, 0o755)
    alerts = []
    area.saveCurrent()
    precondition(alerts.isEmpty && read(chm) == "#echo\n" && stat(chm.path, &st) == 0 && st.st_mode & 0o777 == 0o755, "chmod after open is kept, no stale question: \(alerts) \(String(st.st_mode & 0o777, radix: 8))")
    // a plain 0755 file keeps its bits too, and an unchanged disk saves without asking
    let script = file("run.sh", "echo\n", mode: 0o755)
    area.open(script)
    area.current!.textView.insertText("#", replacementRange: NSRange(location: 0, length: 0))
    alerts = []
    area.saveCurrent()
    precondition(alerts.isEmpty && read(script) == "#echo\n" && stat(script.path, &st) == 0 && st.st_mode & 0o777 == 0o755, "0755 kept, no question: \(alerts)")
}

/// Restricted status for the active doc, and trustWorkspace (with its refusal), on a temp root.
func trustStatusSelfTest() {
    let hub = LSPHub.shared, defaults = UserDefaults.standard, key = "lide.trustedRoots"
    let savedTrust = defaults.object(forKey: key), savedRoot = hub.root
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-trust-\(getpid())").resolvingSymlinksInPath()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer {
        hub.root = savedRoot; try? FileManager.default.removeItem(at: dir)
        if let s = savedTrust { defaults.set(s, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
    let src = dir.appendingPathComponent("a.go")
    try? "package main\n".write(to: src, atomically: true, encoding: .utf8)
    hub.root = dir
    let area = EditorArea()
    var last: StatusInfo?
    area.onStatus = { last = $0 }
    area.open(src)
    precondition(area.statusInfo().lsp == "Restricted", "untrusted folder: Restricted, got \(area.statusInfo().lsp)")
    precondition(LSPHub.trust(dir), "trust the temp root")
    precondition(last != nil && last?.lsp != "Restricted" && area.statusInfo().lsp != "Restricted", "trusted: status leaves Restricted")
}

/// Fixes from the final review: jump while streaming, stale completion range, BOM, Find Next off main, first colors of a big file.
func reviewSelfTest() {
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    let wasActive = Bench.active
    Bench.active = true // no LSP
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-review-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; try? FileManager.default.removeItem(at: dir) }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    win.contentView?.layoutSubtreeIfNeeded()
    func make(_ name: String, _ s: String) -> URL { let u = dir.appendingPathComponent(name); try? s.write(to: u, atomically: true, encoding: .utf8); return u }

    // jump while the file still streams in lands on the right line
    var s = ""
    for i in 0..<60000 { s += "line \(i) of the file\n" }
    area.open(make("b.txt", s))
    var d = area.current!
    precondition(!d.loaded, "the file is bigger than the first chunk, so it is still streaming")
    area.select(line: 50000, col: 0, len: 4)
    spin(20) { d.loaded && d.textView.selectedRange().length == 4 }
    let sel = d.textView.selectedRange()
    precondition(Doc.lineIndex(d.starts, sel.location) + 1 == 50000 && sel.length == 4, "select while streaming: line \(Doc.lineIndex(d.starts, sel.location) + 1)")

    // completion accepted after typing on: the server's range [0,2) is stale, "fmt" replaces "fmt", not "fmtt"
    area.open(make("a.txt", "fm\n"))
    d = area.current!
    let tv = d.textView
    tv.setSelectedRange(NSRange(location: 2, length: 0))
    let edit = (range: LSPRange(start: LSPPosition(line: 0, col: 0), end: LSPPosition(line: 0, col: 2)), newText: "fmt")
    area.ui.items = [LSPCompletionItem(label: "fmt", kind: 9, detail: nil, insertText: "fmt", edit: edit, sortText: "fmt")]
    area.ui.wordStart = 0
    area.ui.incomplete = false
    area.refilterCompletion(d)
    tv.insertText("t", replacementRange: tv.selectedRange())
    area.acceptCompletion(0)
    precondition(d.ns as String == "fmt\n", "stale completion range: \((d.ns as String).debugDescription)")
    // text on the next line is never swallowed
    area.open(make("a2.txt", "fm\nxyz\n"))
    d = area.current!
    d.textView.setSelectedRange(NSRange(location: 2, length: 0))
    area.ui.items = [LSPCompletionItem(label: "fmt", kind: 9, detail: nil, insertText: "fmt", edit: edit, sortText: "fmt")]
    area.ui.shown = area.ui.items
    area.acceptCompletion(0)
    precondition(d.ns as String == "fmt\nxyz\n", "completion at line end: \((d.ns as String).debugDescription)")

    // a UTF-8 byte order mark comes back on save
    let bom = dir.appendingPathComponent("bom.txt")
    try? (Data([0xEF, 0xBB, 0xBF]) + Data("hello\r\n".utf8)).write(to: bom)
    area.open(bom)
    d = area.current!
    d.textView.insertText("Z", replacementRange: NSRange(location: d.ns.length, length: 0))
    area.saveCurrent()
    precondition([UInt8]((try? Data(contentsOf: bom)) ?? Data()) == [0xEF, 0xBB, 0xBF] + Array("hello\r\nZ".utf8), "BOM kept on save")
    let plain = make("nobom.txt", "x\n")
    area.open(plain)
    d = area.current!
    d.textView.insertText("Z", replacementRange: NSRange(location: 0, length: 0))
    area.saveCurrent()
    precondition([UInt8]((try? Data(contentsOf: plain)) ?? Data()) == Array("Zx\n".utf8), "no BOM added")

    // Find Next in a big file works off the main thread and still lands on the next match
    var big = ""
    big.reserveCapacity(10 << 20)
    for i in 0..<400_000 { big += "row \(i) the end of it\n" }
    area.open(make("big.txt", big))
    d = area.current!
    precondition(d.large, "over 8 MB")
    let gutterAtOpen = d.gutter?.ruleThickness
    spin(60) { d.loaded }
    precondition(d.expectedLines > 0 && d.gutter?.ruleThickness == gutterAtOpen, "gutter sized for the whole file at open, no widening mid-load: \(String(describing: gutterAtOpen)) -> \(String(describing: d.gutter?.ruleThickness))")
    area.showFind()
    area.findBar.set(query: "the")
    area.runFind()
    let from = d.ns.length / 2
    d.textView.setSelectedRange(NSRange(location: from, length: 0))
    area.findNext()
    spin(10) { d.textView.selectedRange().location >= from && d.textView.selectedRange().length == 3 }
    let hit = d.textView.selectedRange()
    precondition(hit.location >= from && hit.length == 3 && d.ns.substring(with: hit) == "the", "find next in a large file: \(hit)")
    // the search window starts mid-line: ^ must not match at the cut
    area.findBar.setRegex(true)
    area.findBar.set(query: "^.")
    let cut = hit.location + 1 // between "t" and "he"
    d.textView.setSelectedRange(NSRange(location: cut, length: 0))
    area.findNext()
    spin(10) { d.textView.selectedRange().length == 1 }
    let lineHit = d.textView.selectedRange()
    precondition(lineHit.length == 1 && lineHit.location > cut && d.ns.character(at: lineHit.location - 1) == 10 && d.ns.substring(with: lineHit) == "r", "^ in a large-file window: \(lineHit)")
    area.findBar.setRegex(false)
    area.closeFind()

    // a big TS file has colors on its first screen before the load is done
    var ts = ""
    let unit = "export function f(a: number, b: string): Promise<void> { const x = [1, 2, 3].map((n) => n * 2); return g(\"s\" + b, x) }\n"
    while ts.utf8.count < 600_000 { ts += unit }
    area.open(make("first.ts", ts))
    d = area.current!
    precondition(!d.loaded && d.syntax.ts == nil && d.syntax.quick != nil, "quick parse is ready while the load runs")
    var run = NSRange(location: 0, length: 0)
    precondition(d.textView.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: &run) != nil && d.painted.length > 0, "first screen is colored")
    spin(60) { d.loaded && d.syntax.ts != nil }
    precondition(d.syntax.ts != nil && d.syntax.quick == nil, "the full parse replaces the quick one")

    // the caret starts at the top, also after the rest streamed in
    area.open(make("top.ts", ts))
    d = area.current!
    precondition(d.textView.selectedRange() == NSRange(location: 0, length: 0), "caret at the top on open: \(d.textView.selectedRange())")
    // an edit before the full parse drops the prefix tree
    precondition(d.syntax.ts == nil && d.syntax.quick != nil, "prefix tree present")
    d.syntaxEdited(NSRange(location: 0, length: 1), delta: 1)
    precondition(d.syntax.quick == nil, "early edit drops the stale prefix tree")
    spin(60) { d.loaded }
    precondition(d.textView.selectedRange() == NSRange(location: 0, length: 0), "caret still at the top after the load: \(d.textView.selectedRange())")
    area.open(make("tiny.txt", "a\nb\n"))
    precondition(area.current!.textView.selectedRange() == NSRange(location: 0, length: 0), "caret at the top of a small file")
}

/// Find and Replace: one match, all matches with regex groups, undo, the LSP feed, and the places it must stay off.
func replaceSelfTest() {
    let wasActive = Bench.active
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-replace-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; try? FileManager.default.removeItem(at: dir) }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    win.contentView?.layoutSubtreeIfNeeded()
    func make(_ name: String, _ s: String) -> URL { let u = dir.appendingPathComponent(name); try? s.write(to: u, atomically: true, encoding: .utf8); return u }
    let src = "package x\n\nfunc a() int { return 1 }\nfunc b() int { return 2 }\n// foo foo\n"
    area.open(make("r.go", src))
    let d = area.current!, tv = d.textView
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    spin(10) { d.syntax.ts != nil }
    precondition(d.syntax.ts != nil, "first parse")
    func caps(_ t: TSDoc, _ s: NSString) -> String { t.highlight(NSRange(location: 0, length: s.length)).map { "\($0.0.location),\($0.0.length),\($0.1)" }.joined(separator: ";") }
    func replaceAllNow() -> Int {
        var n = -1
        area.replaceAll { n = $0 }
        spin(10) { n >= 0 }
        return n
    }
    let shadow = LSPShadow(d.ns.copy() as! NSString, version: 1)
    d.editHook = { r, delta, t in precondition(shadow.applyEdit(edited: r, delta: delta, text: t) != nil, "shadow refused \(r) \(delta)") }
    func inSync(_ what: String) { precondition(shadow.text as String == d.ns as String, "LSP shadow == text after \(what)") }
    area.finder(12)
    precondition(!area.findBar.isHidden && area.findBar.showsReplace && area.findHeight.constant == Style.findH * 2, "tag 12 opens find with the replace row")
    // one at a time: replace the selected match, the next one gets selected
    area.findBar.set(query: "foo")
    area.findBar.setReplacement("bar")
    tv.setSelectedRange(NSRange(location: 0, length: 0))
    area.replaceCurrent()
    precondition(d.ns.substring(with: tv.selectedRange()) == "foo" && tv.selectedRange().location == (d.ns as String as NSString).range(of: "foo").location, "first Replace only selects the first match")
    area.replaceCurrent()
    precondition((d.ns as String).hasSuffix("// bar foo\n") && d.ns.substring(with: tv.selectedRange()) == "foo", "Replace swaps the selected match, selects the next: \((d.ns as String).debugDescription)")
    inSync("replace one")
    // regex with groups, all at once
    area.findBar.set(query: #"func (\w+)\(\) int"#)
    area.findBar.setReplacement("func $1(x int) int")
    // (regex mode is a toggle button: set through the options the bar reports)
    area.findBar.setRegex(true)
    let before = d.ns as String
    let n = replaceAllNow()
    precondition(n == 2 && (d.ns as String) == before.replacingOccurrences(of: "() int", with: "(x int) int"), "regex replace all with $1: \((d.ns as String).debugDescription)")
    inSync("replace all")
    let now = d.ns.copy() as! NSString
    precondition(caps(d.syntax.ts!, now) == caps(TSDoc(.go, text: now), now), "tree-sitter follows the replace")
    // an edit while the replacement is being built: nothing is replaced, the user is told
    area.findBar.set(query: "foo"); area.findBar.setReplacement("Q")
    var told = ""
    alertSink = { told = $0 }
    var got = -1
    area.replaceAll { got = $0 }
    tv.insertText("!", replacementRange: NSRange(location: 0, length: 0)) // same run loop turn, before the answer lands
    spin(10) { got >= 0 }
    alertSink = nil
    precondition(got == 0 && told.contains("changed while Replace All") && (d.ns as String).contains("foo") && !(d.ns as String).contains("Q"), "stale replace aborts: \(told)")
    inSync("aborted replace")
    // ^ is a line start, also when the search starts mid-text: Replace twice reaches line 2, Replace All agrees
    area.open(make("anchor.txt", "aab\naab\n"))
    let ad = area.current!
    area.findBar.setRegex(true)
    area.findBar.set(query: "^a"); area.findBar.setReplacement("X")
    ad.textView.setSelectedRange(NSRange(location: 0, length: 0))
    area.replaceCurrent(); area.replaceCurrent() // first selects, second replaces
    area.replaceCurrent(); area.replaceCurrent()
    precondition(ad.ns as String == "Xab\nXab\n", "one at a time with an anchor: \((ad.ns as String).debugDescription)")
    area.open(make("anchor2.txt", "aab\naab\n"))
    let ad2 = area.current!
    area.replaceAll { _ in }
    spin(10) { (ad2.ns as String) != "aab\naab\n" }
    precondition(ad2.ns as String == "Xab\nXab\n", "replace all with an anchor: \((ad2.ns as String).debugDescription)")
    // zero-length matches: Replace All puts text at each line start, Replace does it one at a time
    area.open(make("empty.txt", "a\nb"))
    let ed = area.current!
    area.findBar.set(query: "^"); area.findBar.setReplacement("> ")
    area.replaceAll { _ in }
    spin(10) { (ed.ns as String) != "a\nb" }
    precondition(ed.ns as String == "> a\n> b", "replace all with ^: \((ed.ns as String).debugDescription)")
    area.open(make("empty2.txt", "a\nb"))
    let ed2 = area.current!
    area.findBar.set(query: "$"); area.findBar.setReplacement(";")
    ed2.textView.setSelectedRange(NSRange(location: 0, length: 0))
    area.replaceCurrent()
    precondition(ed2.ns as String == "a\nb" && ed2.textView.selectedRange() == NSRange(location: 1, length: 0), "first Replace only selects the empty match")
    area.replaceCurrent(); area.replaceCurrent()
    precondition(ed2.ns as String == "a;\nb;", "one at a time with $, no double insert: \((ed2.ns as String).debugDescription)")
    area.findBar.setRegex(false)
    area.closeFind()
    area.showFind()
    precondition(!area.findBar.showsReplace && area.findHeight.constant == Style.findH, "plain Cmd-F reopens without the replace row")
    area.show(d)
    // a literal "$1" stays literal when regex is off
    area.findBar.setRegex(false)
    area.findBar.set(query: "bar")
    area.findBar.setReplacement("$1")
    spin(0.05) { false } // close the undo group of the edits before
    _ = replaceAllNow()
    spin(0.05) { false }
    precondition((d.ns as String).hasSuffix("// $1 foo\n"), "no regex: the replacement is plain text")
    inSync("literal replace")
    // undo: put back as the reverse edit (a headless text view registers no undo); redo through the same path
    precondition(d.undo.canUndo, "replace all registered undo")
    d.undo.undo()
    precondition((d.ns as String).hasSuffix("// bar foo\n") && d.undo.canUndo, "ONE undo step undoes the whole replace all: \((d.ns as String).debugDescription)")
    inSync("undo")
    // off for read-only and large docs
    var bad = Data("a foo b\n".utf8); bad.append(0xFF)
    try? bad.write(to: dir.appendingPathComponent("bad.bin"))
    alertSink = { _ in }
    area.open(dir.appendingPathComponent("bad.bin"))
    alertSink = nil
    area.findBar.set(query: "foo"); area.findBar.setReplacement("z")
    precondition(area.current!.readOnlyReason != nil && !area.canReplace && replaceAllNow() == 0 && (area.current!.ns as String).contains("foo"), "read-only: replace is off")
}

/// The text must start right of the gutter whenever a doc is shown: the clip's origin is -inset (not 0, which hides the first column under the line numbers).
func scrollSelfTest() {
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    let wasActive = Bench.active
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-scroll-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; try? FileManager.default.removeItem(at: dir) }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    func make(_ name: String, _ s: String) -> URL { let u = dir.appendingPathComponent(name); try? s.write(to: u, atomically: true, encoding: .utf8); return u }
    func atGutter(_ d: Doc, _ when: String) {
        let clip = d.scroll.contentView
        precondition(clip.contentInsets.left > 0 && clip.bounds.origin.x == -clip.contentInsets.left, "text starts right of the gutter \(when): clip x \(clip.bounds.origin.x), inset \(clip.contentInsets.left)")
    }
    // like the real app: the first file opens (from the command line) before the window has been laid out
    let small = make("s.go", "package x\n\nfunc a() {}\n")
    area.open(small)
    var d = area.current!
    win.contentView = area.view
    win.contentView?.layoutSubtreeIfNeeded()
    atGutter(d, "after layout")
    spin(0.3) { false }
    atGutter(d, "after a moment")
    var big = ""
    for i in 0..<60000 { big += "line \(i) of the file\n" } // more than a first chunk: streams in, the gutter grows
    area.open(make("b.txt", big))
    d = area.current!
    atGutter(d, "streaming doc, right after open")
    spin(20) { d.loaded }
    atGutter(d, "after the load")
    area.select(line: 50000, col: 0, len: 4)
    spin(1) { false }
    atGutter(d, "after a jump")
    area.show(area.docs[0])
    atGutter(area.docs[0], "after a tab switch")
    area.show(d)
    atGutter(d, "after switching back")
}

/// Tab / Shift-Tab on a column selection or whole lines, through the editor (LSP feed, tree-sitter), and word wrap.
func indentBlockSelfTest() {
    // plain text view, four-space unit
    let bt = NSTextView()
    let ind = "    "
    bt.string = "a => 1\nbb => 2\nc\n"
    let col = { (a: Int, b: Int, c: Int) in [NSRange(location: a, length: 2), NSRange(location: b, length: 2), NSRange(location: c, length: 0)].map { NSValue(range: $0) } }
    bt.selectedRanges = col(2, 10, 15)
    precondition(indentBlock(bt, unit: ind, out: false) && bt.string == "a \(ind)=> 1\nbb \(ind)=> 2\nc\n", "block indent: \(bt.string)")
    precondition(bt.selectedRanges.map(\.rangeValue) == [NSRange(location: 2 + ind.count, length: 2), NSRange(location: 10 + 2 * ind.count, length: 2)], "block keeps selection")
    _ = indentBlock(bt, unit: ind, out: true)
    precondition(bt.string == "a => 1\nbb => 2\nc\n", "block outdent: \(bt.string)")
    bt.selectedRanges = [NSValue(range: NSRange(location: 0, length: 3))]
    precondition(!indentBlock(bt, unit: ind, out: false), "one-line selection: normal Tab")
    bt.string = "a\n\n  b\nc\n"
    bt.setSelectedRange(NSRange(location: 0, length: 6)) // "a" through "  b", empty line between
    precondition(indentBlock(bt, unit: ind, out: false) && bt.string == "\(ind)a\n\n\(ind)  b\nc\n", "line indent: \(bt.string)")
    precondition(bt.selectedRange() == NSRange(location: 0, length: 6 + 2 * ind.count), "line indent keeps lines selected: \(bt.selectedRange())")
    _ = indentBlock(bt, unit: ind, out: true)
    precondition(bt.string == "a\n\n  b\nc\n" && bt.selectedRange() == NSRange(location: 0, length: 6), "line outdent: \(bt.string) \(bt.selectedRange())")
    bt.string = "x\n\tfoo\n"
    bt.setSelectedRange(NSRange(location: 4, length: 0)) // caret inside "\tfoo"
    precondition(indentBlock(bt, unit: ind, out: true) && bt.string == "x\nfoo\n" && bt.selectedRange().location == 3, "caret outdent: \(bt.string)")

    // through the editor: a Go file (tabs) gets tabs, LSP shadow and tree-sitter follow the multi-line edit
    let wasActive = Bench.active, wasWrap = Prefs.wordWrap
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-indent-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; Prefs.wordWrap = wasWrap; try? FileManager.default.removeItem(at: dir) }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    win.contentView?.layoutSubtreeIfNeeded()
    let u = dir.appendingPathComponent("i.go")
    try? "package x\n\nfunc a() {\n\tx := 1\n\t_ = x\n}\n".write(to: u, atomically: true, encoding: .utf8)
    area.open(u)
    let d = area.current!, tv = d.textView
    let end = Date(timeIntervalSinceNow: 10)
    while d.syntax.ts == nil && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    precondition(d.syntax.ts != nil && d.usesTabs, "go file parsed, indented with tabs")
    let shadow = LSPShadow(d.ns.copy() as! NSString, version: 1)
    d.editHook = { r, delta, t in precondition(shadow.applyEdit(edited: r, delta: delta, text: t) != nil, "shadow refused \(r) \(delta)") }
    let body = (d.ns as String as NSString).range(of: "\tx := 1\n\t_ = x\n")
    tv.setSelectedRange(body)
    precondition(area.textView(tv, doCommandBy: #selector(NSResponder.insertTab(_:))), "Tab on two lines is ours")
    precondition(d.ns as String == "package x\n\nfunc a() {\n\t\tx := 1\n\t\t_ = x\n}\n", "go block indent uses tabs: \((d.ns as String).debugDescription)")
    precondition(shadow.text as String == d.ns as String, "LSP shadow follows block indent")
    precondition(area.textView(tv, doCommandBy: #selector(NSResponder.insertBacktab(_:))), "Shift-Tab is ours")
    precondition(d.ns as String == "package x\n\nfunc a() {\n\tx := 1\n\t_ = x\n}\n" && shadow.text as String == d.ns as String, "block outdent back: \((d.ns as String).debugDescription)")
    let now = d.ns.copy() as! NSString
    let caps = { (t: TSDoc) in t.highlight(NSRange(location: 0, length: now.length)).map { "\($0.0.location),\($0.0.length),\($0.1)" }.joined(separator: ";") }
    precondition(caps(d.syntax.ts!) == caps(TSDoc(.go, text: now)), "tree-sitter follows block indent")

    // word wrap: the view fills the window, no sideways scroll, a long line takes several rows
    tv.insertText("// " + String(repeating: "word ", count: 200) + "\n", replacementRange: NSRange(location: d.ns.length, length: 0))
    Prefs.wordWrap = true
    area.applyFont()
    let fill = d.scroll.contentSize.width - d.scroll.contentView.contentInsets.left
    precondition(abs(tv.frame.width - fill) < 1 && !d.scroll.hasHorizontalScroller, "wrap: width \(tv.frame.width) fill \(fill)")
    let lm = tv.layoutManager!, longLine = (d.ns as String as NSString).range(of: "// word")
    var rows = 0, g = lm.glyphRange(forCharacterRange: (d.ns as NSString).lineRange(for: longLine), actualCharacterRange: nil)
    lm.enumerateLineFragments(forGlyphRange: g) { _, _, _, _, _ in rows += 1 }
    precondition(rows > 1, "long line wraps: \(rows) rows")
    let li = Doc.lineIndex(d.starts, longLine.location)
    let row1 = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: d.starts[li]), effectiveRange: nil)
    precondition(abs(d.lineHeight(li, first: row1) - CGFloat(rows) * row1.height) < 1, "bars and guides cover all \(rows) rows: \(d.lineHeight(li, first: row1))")
    Prefs.wordWrap = false
    area.applyFont()
    precondition(tv.frame.width > fill && d.scroll.hasHorizontalScroller, "no wrap: wide view again")
    g = lm.glyphRange(forCharacterRange: (d.ns as NSString).lineRange(for: longLine), actualCharacterRange: nil)
    rows = 0
    lm.enumerateLineFragments(forGlyphRange: g) { _, _, _, _, _ in rows += 1 }
    precondition(rows == 1, "no wrap: one row, got \(rows)")
    print("indent block selftest ok")
}

/// Status bar values like VS Code (indent, encoding, line endings, selection, Col with tabs) and what a narrow bar drops.
func statusBarSelfTest() {
    let wasActive = Bench.active
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-status-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; try? FileManager.default.removeItem(at: dir) }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    func open(_ name: String, _ data: Data) -> Doc { let u = dir.appendingPathComponent(name); try? data.write(to: u); area.open(u); return area.current! }

    let g = open("a.go", Data("package x\n\nfunc a() {\n\tx := 1\n}\n".utf8))
    g.textView.setSelectedRange(NSRange(location: (g.ns as String as NSString).range(of: "x :=").location, length: 0))
    var st = area.statusInfo()
    precondition(st.indent == "Tab Size: \(Prefs.tabSize)" && st.encoding == "UTF-8" && st.eol == "LF", "go file: \(st)")
    precondition(st.line == 4 && st.col == Prefs.tabSize + 1 && st.position == "Ln 4, Col \(Prefs.tabSize + 1)", "Col counts the tab's columns: \(st.position)")
    g.textView.setSelectedRange(NSRange(location: 0, length: 7))
    precondition(area.statusInfo().position == "Ln 1, Col 1 (7 selected)", "selection count: \(area.statusInfo().position)")
    g.textView.selectedRanges = [NSRange(location: 0, length: 1), NSRange(location: 11, length: 1)].map { NSValue(range: $0) }
    precondition(area.statusInfo().position.hasSuffix("(2 selections)"), "several selections: \(area.statusInfo().position)")

    let t = open("b.ts", Data([0xEF, 0xBB, 0xBF]) + Data("function f() {\r\n  return 1\r\n}\r\n".utf8))
    st = area.statusInfo()
    precondition(t.crlf && st.indent == "Spaces: 2" && st.encoding == "UTF-8 with BOM" && st.eol == "CRLF" && st.lang == "TypeScript", "ts file: \(st)")
    // Enter and paste keep the file's line endings: CRLF in, CRLF out; CRLF pasted into an LF file becomes LF
    let ret = (t.ns as String as NSString).range(of: "return 1")
    t.textView.setSelectedRange(NSRange(location: NSMaxRange(ret), length: 0))
    _ = area.textView(t.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    let pb = NSPasteboard(name: .init("lide-selftest-\(getpid())"))
    pb.clearContents(); pb.setString("a\nb", forType: .string)
    _ = t.textView.readSelection(from: pb, type: .string)
    let tt = t.ns as String
    precondition(tt == "function f() {\r\n  return 1\r\n  a\r\nb\r\n}\r\n", "CRLF kept: \(tt.debugDescription)")
    area.show(g)
    pb.clearContents(); pb.setString("// p\r\n// q\r\n", forType: .string)
    g.textView.setSelectedRange(NSRange(location: 0, length: 0))
    _ = g.textView.readSelection(from: pb, type: .string)
    precondition((g.ns as String).hasPrefix("// p\n// q\npackage") && !(g.ns as String).contains("\r"), "LF file gets LF: \((g.ns as String).prefix(20).debugDescription)")
    pb.releaseGlobally()

    // narrow bar: encoding, then line endings, then indent go first; position, language and LSP stay
    let bar = StatusBar(frame: NSRect(x: 0, y: 0, width: 1000, height: Style.statusH))
    bar.info = StatusInfo(errors: 1, warnings: 2, line: 10, col: 3, lang: "Go", lsp: "gopls", lspLook: .ready, indent: "Tab Size: 4", encoding: "UTF-8 with BOM", eol: "LF")
    precondition(bar.visibleTexts() == ["Ln 10, Col 3", "Tab Size: 4", "UTF-8 with BOM", "LF", "Go", "gopls"], "wide bar: \(bar.visibleTexts())")
    bar.frame.size.width = 330
    let narrow = bar.visibleTexts()
    precondition(!narrow.contains("UTF-8 with BOM") && narrow.contains("Ln 10, Col 3") && narrow.contains("Go") && narrow.contains("gopls"), "narrow bar: \(narrow)")
    bar.frame.size.width = 120
    precondition(bar.visibleTexts() == ["Ln 10, Col 3", "Go", "gopls"], "tiny bar keeps the essentials: \(bar.visibleTexts())")
    // the language/LSP menu without a server: says why, always offers the settings page
    _ = open("c.md", Data("# hi\n".utf8))
    precondition(area.lspMenu().items.map(\.title) == ["No language server for Markdown", "", "Change Language", "Language Servers…"], "md menu: \(area.lspMenu().items.map(\.title))")
    area.show(g)
    let gm = area.lspMenu().items.map(\.title)
    precondition(gm.first == "gopls: not started, this folder is not trusted" && gm.last == "Language Servers…", "untrusted go menu: \(gm)")
    var shown = false
    area.onShowServers = { shown = true }
    (area.lspMenu().items.last as? ActionItem).map { _ = $0.target?.perform($0.action, with: $0) }
    precondition(shown, "Language Servers… opens settings")
    precondition(shortVersion(#"{"GoVersion":"go1.23","Main":{"Path":"golang.org/x/tools/gopls","Version":"v0.22.0"}}"#) == "v0.22.0", "gopls build info")
    precondition(shortVersion("4.3.3") == "4.3.3" && shortVersion("0.3.2 (abc 2024-01-01)") == "0.3.2" && shortVersion("") == nil, "plain versions")
    // typescript-language-server: the global TypeScript next to the server, only when the project has none
    let tsTmp = dir.appendingPathComponent("tsfb"), fm = FileManager.default
    let gl = tsTmp.appendingPathComponent("g/lib/node_modules"), proj = tsTmp.appendingPathComponent("proj/sub")
    for p in ["typescript-language-server/lib", "typescript/lib"] { try? fm.createDirectory(at: gl.appendingPathComponent(p), withIntermediateDirectories: true) }
    try? fm.createDirectory(at: proj, withIntermediateDirectories: true)
    try? fm.createDirectory(at: tsTmp.appendingPathComponent("g/bin"), withIntermediateDirectories: true)
    fm.createFile(atPath: gl.appendingPathComponent("typescript-language-server/lib/cli.mjs").path, contents: Data())
    fm.createFile(atPath: gl.appendingPathComponent("typescript/lib/tsserver.js").path, contents: Data())
    let bin = tsTmp.appendingPathComponent("g/bin/typescript-language-server")
    try? fm.createSymbolicLink(at: bin, withDestinationURL: gl.appendingPathComponent("typescript-language-server/lib/cli.mjs"))
    let fb = LSPHub.tsserverFallback(exe: bin.path, root: proj)
    precondition(fb.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() } == gl.appendingPathComponent("typescript/lib/tsserver.js").resolvingSymlinksInPath(), "global fallback: \(fb ?? "nil")")
    let local = tsTmp.appendingPathComponent("proj/node_modules/typescript/lib")
    try? fm.createDirectory(at: local, withIntermediateDirectories: true)
    fm.createFile(atPath: local.appendingPathComponent("tsserver.js").path, contents: Data())
    precondition(LSPHub.tsserverFallback(exe: bin.path, root: proj) == nil, "a parent folder's own TypeScript wins")
    print("status bar selftest ok")
}

/// What the status bar items do: go to line, line endings, indentation, language. Each rewrite is one undo step.
func statusActionsSelfTest() {
    let wasActive = Bench.active, wasTab = UserDefaults.standard.object(forKey: "tabSize")
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-actions-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer {
        Bench.active = wasActive
        if let wasTab { UserDefaults.standard.set(wasTab, forKey: "tabSize") } else { UserDefaults.standard.removeObject(forKey: "tabSize") }
        try? FileManager.default.removeItem(at: dir)
    }
    Prefs.tabSize = 4
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    let src = "package x\n\nfunc a() {\n\tx := 1\n\t_ = x\n}\n"
    let u = dir.appendingPathComponent("a.go")
    try? src.write(to: u, atomically: true, encoding: .utf8)
    area.open(u)
    let d = area.current!
    spin(10) { d.syntax.ts != nil }

    precondition(parseLineCol("42:7")! == (42, 7) && parseLineCol(" 3 ")! == (3, 1) && parseLineCol("x") == nil && parseLineCol("0") == nil, "line:col parsing")
    area.goTo(line: 4, column: 5) // just past the tab
    precondition(area.statusInfo().position == "Ln 4, Col 5" && d.ns.character(at: d.textView.selectedRange().location) == 120, "go to line 4 col 5: \(area.statusInfo().position)")
    area.goTo(line: 99, column: 99)
    precondition(area.statusInfo().line == 7, "past the end clamps to the last line: \(area.statusInfo().position)")

    // line endings: one edit, status follows, undo puts LF back
    spin(0.05) { false }
    area.setLineEndings(d, crlf: true)
    precondition(d.crlf && d.ns as String == src.replacingOccurrences(of: "\n", with: "\r\n") && area.statusInfo().eol == "CRLF", "to CRLF: \((d.ns as String).debugDescription)")
    spin(0.05) { false }
    d.undo.undo()
    precondition(!d.crlf && d.ns as String == src, "undo CRLF: \((d.ns as String).debugDescription)")
    precondition(area.eolMenu().items.map(\.state) == [.on, .off], "eol menu checks LF")

    // indentation: convert tabs to spaces, the override survives a settings change, undo restores both
    area.convertIndentation(d, toTabs: false)
    precondition(d.ns as String == src.replacingOccurrences(of: "\t", with: "    ") && !d.usesTabs && area.statusInfo().indent == "Spaces: 4", "to spaces: \((d.ns as String).debugDescription) \(area.statusInfo().indent)")
    area.applyFont() // settings changed: detection must not win over the user's pick
    precondition(!d.usesTabs, "override kept after applyFont")
    spin(0.05) { false }
    d.undo.undo()
    precondition(d.ns as String == src && d.indentOverride == nil && d.usesTabs, "undo indent convert: text \((d.ns as String) == src) override \(String(describing: d.indentOverride)) tabs \(d.usesTabs) \((d.ns as String).debugDescription)")
    d.undo.redo()
    precondition(d.ns as String == src.replacingOccurrences(of: "\t", with: "    ") && !d.usesTabs && d.indentOverride != nil, "redo indent convert")
    spin(0.05) { false }
    d.undo.undo()
    precondition(d.ns as String == src && d.usesTabs, "undo again")
    area.setIndent(d, tabs: false, step: 2)
    precondition(area.statusInfo().indent == "Spaces: 2" && area.indentMenu().items.first { $0.state == .on }?.title == "Indent Using 2 Spaces", "pick 2 spaces")
    area.setIndent(d, tabs: nil)
    precondition(area.statusInfo().indent == "Tab Size: 4", "detect again")

    // language: plain text drops the grammar, auto detect brings Go back
    area.setLanguage(d, nil)
    precondition(d.lang == nil && d.syntax.ts == nil && area.statusInfo().lang == "Plain Text", "plain text")
    area.setLanguage(d, Lang(d.url))
    spin(10) { d.syntax.ts != nil }
    precondition(d.lang == .go && d.syntax.ts != nil && area.statusInfo().lang == "Go", "back to Go, parsed")
    let sub = area.lspMenu().items.first { $0.title == "Change Language" }?.submenu
    precondition(sub?.items.first?.title == "Auto Detect (Go)" && sub?.items.first { $0.state == .on }?.title == "Go", "language submenu")
    print("status actions selftest ok")
}

/// Finder/Dock opens and window drops: folders become the project, files open as tabs, dropped files are not pasted as text.
func replaceInFilesSelfTest() {
    let wasActive = Bench.active
    Bench.active = true
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-rif-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { Bench.active = wasActive; try? FileManager.default.removeItem(at: dir) }
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    let area = EditorArea()
    let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    win.contentView = area.view
    let a = dir.appendingPathComponent("a.go"), b = dir.appendingPathComponent("b.txt"), bad = dir.appendingPathComponent("bad.txt")
    try? "Foo foo FOO fooo\n".write(to: a, atomically: true, encoding: .utf8)
    try? "foo\n".write(to: b, atomically: true, encoding: .utf8)
    try? Data([0x66, 0x6f, 0x6f, 0xff]).write(to: bad) // not UTF-8: opens read-only
    area.open(b)
    let db = area.current!
    spin(5) { db.loaded }
    db.textView.insertText("foo ", replacementRange: NSRange(location: 0, length: 0)) // unsaved edit: replaced in the editor's text, not the disk's

    var result: (Int, [String])?
    area.replaceInFiles("foo", with: "bar", in: [a, b, bad]) { result = ($0, $1) }
    spin(10) { result != nil }
    let da = area.docs.first { $0.url.lastPathComponent == "a.go" }
    precondition(result?.0 == 6 && result?.1 == ["bad.txt"], "lower-case query ignores case; read-only skipped: \(String(describing: result))")
    precondition(da?.textView.string == "bar bar bar baro\n" && db.textView.string == "bar bar\n", "replaced: \(da?.textView.string ?? "-") / \(db.textView.string)")
    precondition(da?.dirty == true && (try? String(contentsOf: a, encoding: .utf8)) == "Foo foo FOO fooo\n", "left unsaved for review")
    precondition(area.current === db, "other files open in the background")
    da!.undo.undo()
    precondition(da?.textView.string == "Foo foo FOO fooo\n", "one undo step per file")
    result = nil
    area.replaceInFiles("Foo", with: "X", in: [a]) { result = ($0, $1) }
    spin(10) { result != nil }
    precondition(result?.0 == 1 && da?.textView.string == "X foo FOO fooo\n", "a capital letter matches case")
}

func openSelfTest() {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lide-open-\(getpid())").standardizedFileURL
    let proj = tmp.appendingPathComponent("proj"), other = tmp.appendingPathComponent("other")
    try? FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let a = proj.appendingPathComponent("a.go"), b = other.appendingPathComponent("b.txt"), c = other.appendingPathComponent("c.txt")
    for f in [a, b, c] { try? "x\n".write(to: f, atomically: true, encoding: .utf8) }
    let lastRoot = UserDefaults.standard.string(forKey: "lastRoot") // openRoot saves it: keep the user's
    defer {
        if let lastRoot { UserDefaults.standard.set(lastRoot, forKey: "lastRoot") } else { UserDefaults.standard.removeObject(forKey: "lastRoot") }
        try? FileManager.default.removeItem(at: tmp)
    }
    let d = AppDelegate()
    d.headless = true
    d.application(NSApp, open: [a]) // before the window: kept for didFinishLaunching
    precondition(d.window == nil, "an early open does not build the window")
    d.buildWindow()
    func names() -> [String] { d.editor.docs.map { $0.url.lastPathComponent } }
    d.open([a])
    precondition(d.search.root?.path == proj.path && names() == ["a.go"], "a file with no project: its folder becomes the project")
    d.open([b])
    precondition(d.search.root?.path == proj.path && names() == ["a.go", "b.txt"], "a file outside the project opens as a tab, project kept")
    d.open([other])
    precondition(d.search.root?.path == other.path && names() == ["a.go", "b.txt"], "a folder becomes the project, tabs kept")
    d.open([b])
    precondition(names() == ["a.go", "b.txt"] && d.editor.current?.url.lastPathComponent == "b.txt", "an open file is shown, not opened twice")

    let pb = NSPasteboard(name: NSPasteboard.Name("lide-open-test-\(getpid())"))
    defer { pb.releaseGlobally() }
    pb.clearContents()
    pb.writeObjects([c as NSURL])
    precondition(RootView.fileURLs(pb).map(\.path) == [c.path], "file URLs read from a drop")
    let tv = d.editor.current!.textView
    let before = tv.string
    let drop = FakeDrop(pb)
    precondition(tv.draggingEntered(drop) == .copy, "the text view takes file drags as opens")
    precondition(tv.performDragOperation(drop), "file drop on the text accepted")
    RunLoop.main.run(until: Date() + 0.1) // the open runs after the drop returns
    precondition(names() == ["a.go", "b.txt", "c.txt"] && tv.string == before, "dropped file opens as a tab, its path is not typed into the text: \(names())")
    pb.clearContents()
    pb.setString("hi", forType: .string)
    precondition(RootView.fileURLs(pb).isEmpty && d.rootView.draggingEntered(FakeDrop(pb)) == [], "text drags are not file opens")
}

private final class FakeDrop: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(_ pb: NSPasteboard) { draggingPasteboard = pb }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
