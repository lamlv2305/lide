import AppKit

// Editor UI shared parts: diagnostic marks, UI state, text helpers, find engine. The EditorArea features live beside this
// file (EditorFind, EditorPopups, EditorStatus, EditorWiring). Everything LSP-related is async, never blocks main, and drops
// a reply when the doc changed or the pointer/caret moved on.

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
    var askedAt: Int? // word start of the completion request on its way, so typing on does not ask again
    // go back / forward (EditorNav.swift)
    var back: [NavSpot] = []
    var forward: [NavSpot] = []
    var blameWork: DispatchWorkItem? // inline blame, once the caret rests
    var blaming = false, blameAgain = false // a git blame is running; the caret moved meanwhile
    var highlightWork: DispatchWorkItem? // the documentHighlight question, once the caret rests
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
    func diagLines(in chars: NSRange) -> [Int: Int] { diagMarks(in: chars, everyLine: true).mapValues(\.severity) }

    /// Worst mark per line (the first one on a tie), from the marks inside chars. everyLine: on each line a mark covers
    /// (gutter dots), else only on its first line (the message after the line).
    func diagMarks(in chars: NSRange, everyLine: Bool = false) -> [Int: DiagMark] {
        guard let lm = textView.layoutManager, chars.length > 0 else { return [:] }
        let s = starts
        var out: [Int: DiagMark] = [:]
        var i = chars.location
        while i < NSMaxRange(chars) {
            var run = NSRange(location: 0, length: 0)
            if let m = lm.temporaryAttribute(.lideDiag, atCharacterIndex: i, longestEffectiveRange: &run, in: chars) as? DiagMark {
                let l0 = Doc.lineIndex(s, run.location), l1 = everyLine ? Doc.lineIndex(s, max(run.location, NSMaxRange(run) - 1)) : l0
                for l in l0...l1 where m.severity < (out[l]?.severity ?? 9) { out[l] = m }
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
    case .diff: "Diff"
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
