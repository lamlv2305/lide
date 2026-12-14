import AppKit

extension AppDelegate {
    /// lide <repo>/main.go --search-check: both search panels through the real app. Writes window ids to NSTemporaryDirectory()/lide-search-check for screenshots.
    func searchCheck() {
        func spin(_ s: Double) { RunLoop.main.run(until: Date() + s) }
        func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); exit(1) } }
        func selected() -> String { editor.current.map { ($0.textView.string as NSString).substring(with: $0.textView.selectedRange()) } ?? "" }
        search.show(.files, over: window)
        search.field.stringValue = "notes"
        search.queryChanged()
        for _ in 0..<50 where search.shown.first != "docs/notes.md" { spin(0.1) }
        check(search.shown.first == "docs/notes.md", "file search ranks docs/notes.md first, got \(search.shown.prefix(3))")
        check(!search.files.contains { $0.hasPrefix("build/") }, "ignored files not listed")
        search.pick(0)
        check(editor.current?.url.lastPathComponent == "notes.md", "picked file opens")
        for (q, file) in [("--verbose", "notes.md"), ("target", "notes.md")] {
            search.show(.text, over: window)
            search.field.stringValue = q
            search.queryChanged()
            for _ in 0..<50 where search.hits.isEmpty { spin(0.1) }
            check(!search.hits.isEmpty, "text search finds \(q)")
            check(search.rows.first == .file("docs/notes.md", count: 1) && search.rows.count == 2, "grouped by file: \(search.rows)")
            search.pick(0) // the header opens its first match
            check(editor.current?.url.lastPathComponent == file && selected() == q, "jump selects \(q), got '\(selected())'")
        }
        search.show(.text, over: window)
        search.field.stringValue = "SECRET_IN_IGNORED"
        search.queryChanged()
        spin(1)
        check(search.hits.isEmpty, "ignored files not searched")
        search.field.stringValue = "func"
        search.queryChanged()
        spin(1)
        try? "\(window.windowNumber) \(window.childWindows?.first?.windowNumber ?? 0)".write(toFile: (NSTemporaryDirectory() as NSString).appendingPathComponent("lide-search-check"), atomically: true, encoding: .utf8)
        spin(2.5)
        // tab right-click actions (main.go, notes.md open; both clean)
        check(editor.docs.count == 2, "two tabs open")
        editor.closeTabs(.right, of: editor.docs[0])
        check(editor.docs.map { $0.url.lastPathComponent } == ["main.go"], "close to the right")
        editor.open(URL(fileURLWithPath: (editor.docs[0].url.deletingLastPathComponent().path as NSString).appendingPathComponent("docs/notes.md")))
        editor.closeTabs(.others, of: editor.docs[1])
        check(editor.docs.map { $0.url.lastPathComponent } == ["notes.md"], "close others")
        editor.open(editor.docs[0].url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("main.go"))
        editor.closeTabs(.all, of: editor.docs[0])
        check(editor.docs.isEmpty && editor.current == nil, "close all")
        print("search-check ok")
        exit(0)
    }

    /// lide --edit-check <file>: type, undo, save through the real app, then exit. Use a scratch copy.
    func editCheck() {
        func spin(_ s: Double) { RunLoop.main.run(until: Date() + s) }
        func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); exit(1) } }
        if let root = search.root { LSPHub.trustForThisRun(root) } // a flag the user typed: servers may run, not saved
        guard let d = editor.current else { check(false, "no open doc"); return }
        let clip = d.scroll.contentView
        check(d.scroll.scrollerStyle == .overlay && d.scroll.horizontalScroller?.scrollerStyle == .overlay, "overlay scrollbars")
        check(clip.bounds.origin.x == -clip.contentInsets.left, "text not hidden under the gutter (clip x \(clip.bounds.origin.x), inset \(clip.contentInsets.left))")
        for _ in 0..<100 where d.tokens.isEmpty { spin(0.1) } // let gopls answer
        check(!d.tokens.isEmpty, "LSP tokens after open")
        func checkEdge(_ when: String) {
            // column 0 visible right of the gutter (AppKit's scroll-to-caret may hide the left padding, not text)
            let col0 = d.textView.textContainerOrigin.x + (d.textView.textContainer?.lineFragmentPadding ?? 0)
            check(clip.bounds.origin.x + clip.contentInsets.left <= col0, "text not under gutter \(when) (clip x \(clip.bounds.origin.x), inset \(clip.contentInsets.left))")
        }
        for _ in 0..<20 where d.base == nil { spin(0.1) } // git copy, if the file is in a repo
        let inGit = d.base != nil
        let marksAtOpen = d.marks
        let original = d.textView.string
        d.textView.insertText("// hi\n", replacementRange: NSRange(location: 0, length: 0))
        for _ in 0..<100 where d.tokensVersion != d.version { spin(0.1) }
        let len = (d.textView.string as NSString).length
        check(d.dirty, "dirty after typing")
        check(d.tokensVersion == d.version && !d.tokens.isEmpty, "fresh LSP tokens after edit")
        check(d.tokens.allSatisfy { NSMaxRange($0.0) <= len }, "tokens in range")
        if inGit {
            for _ in 0..<20 where !d.marks.added.contains(0) { spin(0.1) }
            check(d.marks.added.contains(0), "green bar on typed line, got \(d.marks)")
        }
        // to the window, where the menu's undo: lands; a test-launched app has no key window for a nil target
        let sent = NSApp.sendAction(Selector(("undo:")), to: d.textView.window, from: nil)
        check(sent, "undo: handled")
        check(d.textView.string == original, "undo")
        if inGit { // typing Enter like a person: bars should follow within a frame or two
            var ms: [Int] = []
            for _ in 0..<20 {
                d.barsLatency = -1
                d.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                for _ in 0..<500 where d.barsLatency < 0 { spin(0.001) }
                ms.append(Int(d.barsLatency * 1000))
                spin(0.08)
            }
            print("enter -> bars ms:", ms.sorted(), "max", ms.max()!)
            check(ms.max()! < 50, "bars follow typing within 50 ms")
            for _ in 0..<20 { NSApp.sendAction(Selector(("undo:")), to: d.textView.window, from: nil) }
            spin(0.3)
            check(d.textView.string == original, "undo enters")
        }
        if inGit {
            for _ in 0..<20 where d.marks != marksAtOpen { spin(0.1) }
            check(d.marks == marksAtOpen, "bars back after undo")
        }
        d.textView.insertText("// saved\n", replacementRange: NSRange(location: 0, length: 0))
        chmod(d.url.path, 0o755) // after open, like `chmod +x` from a terminal: save must keep the mode the file has NOW (a scratch copy is usually 644)
        NSApp.sendAction(#selector(save(_:)), to: nil, from: nil)
        check((try? String(contentsOf: d.url, encoding: .utf8)) == d.textView.string, "saved bytes match")
        check(!d.dirty, "clean after save")
        let mode = (try? FileManager.default.attributesOfItem(atPath: d.url.path))?[.posixPermissions] as? Int
        check(mode == 0o755, "file mode kept, got \(String(mode ?? -1, radix: 8))")
        let fontAt0 = { (d.textView.textStorage!.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize }
        NSApp.sendAction(#selector(biggerFont(_:)), to: nil, from: nil)
        check(Prefs.font.pointSize == Prefs.defaultFont.pointSize + 1 && fontAt0() == Prefs.font.pointSize, "bigger font applied")
        checkEdge("after bigger font")
        NSApp.sendAction(#selector(resetFont(_:)), to: nil, from: nil)
        check(Prefs.font == Prefs.defaultFont && fontAt0() == Prefs.defaultFont.pointSize, "reset font")
        check(UserDefaults.standard.string(forKey: "fontName") == Prefs.defaultFont.fontName, "font saved")
        checkEdge("after font reset")
        // more digits in the line count -> wider gutter
        let digitsBefore = d.gutter?.ruleThickness ?? 0
        let lines = d.starts.count, digits = max(3, String(lines).count)
        let toNextDigit = Int(pow(10, Double(digits))) - lines + 1
        d.textView.insertText(String(repeating: "\n", count: toNextDigit), replacementRange: NSRange(location: 0, length: 0))
        spin(0.4)
        check((d.gutter?.ruleThickness ?? 0) > digitsBefore, "gutter grows with line count")
        checkEdge("after gutter grew")
        NSApp.sendAction(Selector(("undo:")), to: d.textView.window, from: nil)
        spin(0.4)
        checkEdge("after gutter shrank")
        let lm = d.textView.layoutManager!
        let lineRect = lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        check(lineRect.height == (Prefs.font.pointSize * 1.5).rounded(), "line height 1.5x, got \(lineRect.height)")
        // scroll to the end: regex colors and LSP tokens must follow the viewport
        let ns = { d.textView.string as NSString }
        d.textView.scrollRangeToVisible(NSRange(location: ns().length, length: 0))
        for _ in 0..<100 where d.lsp != nil && !d.tokenRange.contains(ns().length - 2) { spin(0.1) }
        spin(0.3)
        let lastFunc = ns().range(of: "func", options: .backwards)
        if lastFunc.location != NSNotFound {
            let c = d.textView.layoutManager!.temporaryAttribute(.foregroundColor, atCharacterIndex: lastFunc.location, effectiveRange: nil) as? NSColor
            // tree-sitter paints Style palette colors (not Theme's dynamic ones), so compare with the palette for this appearance
            check(c == Style.pal(d.textView.effectiveAppearance).color(for: "keyword"), "keyword colored after scrolling to the end")
        }
        if d.lsp != nil { check(d.tokenRange.contains(ns().length - 2), "LSP tokens cover the end after scrolling") }
        // no wrap: the first line (long, with tabs, in the wide test file) is one visual line
        let firstLine = (d.textView.string as NSString).lineRange(for: NSRange(location: 0, length: 0))
        let glyphs = lm.glyphRange(forCharacterRange: firstLine, actualCharacterRange: nil)
        var fragments = 0
        lm.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, _ in fragments += 1 }
        check(fragments == 1, "first line not wrapped, got \(fragments) line fragments")
        check(d.textView.textLayoutManager == nil && lm.allowsNonContiguousLayout, "TextKit 1, non-contiguous")
        // tab size 8: lines stay one row (width is re-measured) and text stays clear of the gutter
        Prefs.tabSize = 8
        editor.applyFont()
        var frags8 = 0
        lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(forCharacterRange: (d.textView.string as NSString).lineRange(for: NSRange(location: 0, length: 0)), actualCharacterRange: nil)) { _, _, _, _, _ in frags8 += 1 }
        check(frags8 == 1, "first line one row at tab size 8, got \(frags8)")
        checkEdge("at tab size 8")
        UserDefaults.standard.removeObject(forKey: "tabSize")
        editor.applyFont()
        print("edit-check ok")
        exit(0)
    }
}
