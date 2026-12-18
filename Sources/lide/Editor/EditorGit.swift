import AppKit

// Inline blame after the caret's line (who changed it last, and when), and Show Changes: the file's diff against git in a tab.

extension Prefs {
    static var inlineBlame: Bool {
        get { UserDefaults.standard.object(forKey: "inlineBlame") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "inlineBlame") }
    }
}

extension EditorArea {
    /// The caret moved: blame its line once the caret rests. Files git does not know (no base) get nothing.
    func blameSoon(_ d: Doc) {
        ui.blameWork?.cancel()
        guard let tv = d.textView as? EditorTextView else { return }
        let line = Doc.lineIndex(d.starts, tv.selectedRange().location)
        if tv.blame?.line == line, tv.blame?.version == d.version { return }
        tv.setBlame(nil)
        guard Prefs.inlineBlame, d.base != nil, d.loaded, d.ns.length <= 1_000_000, !tv.multi else { return }
        let w = DispatchWorkItem { [weak self, weak d] in
            guard let self, let d, self.current === d else { return }
            if self.ui.blaming { self.ui.blameAgain = true; return } // one git at a time: a slow blame never piles up
            self.ui.blaming = true
            let ver = d.version, url = d.url, text = d.textView.string
            DispatchQueue.global(qos: .utility).async {
                let b = GitBlame.line(url, line: line, text: text)
                DispatchQueue.main.async { [weak self, weak d] in
                    self?.ui.blaming = false
                    if self?.ui.blameAgain == true, let self, let c = self.current { self.ui.blameAgain = false; self.blameSoon(c) }
                    guard let d, d.version == ver, let tv = d.textView as? EditorTextView,
                          Doc.lineIndex(d.starts, tv.selectedRange().location) == line else { return }
                    tv.setBlame(b.map { (line, ver, $0.label()) })
                }
            }
        }
        ui.blameWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    /// The current file against git's staged copy, as a unified diff in a read-only tab.
    func showChanges() {
        guard let d = current, d.viewer == nil else { return }
        guard let old = d.baseLines else { alert("\(d.url.lastPathComponent) is not in git, so there is nothing to compare it with."); return }
        let name = d.url.lastPathComponent, new = d.textView.string.replacingOccurrences(of: "\r\n", with: "\n")
        DispatchQueue.global(qos: .userInitiated).async {
            let out = GitBlame.diff(name: name, old: old.joined(separator: "\n"), new: new)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard let out else { alert("git could not compare \(name)."); return }
                if out.isEmpty { alert("\(name) has no changes."); return }
                self.openText(out, name: name + " changes.diff")
            }
        }
    }

    /// A read-only tab with this text, not on disk.
    @discardableResult
    func openText(_ text: String, name: String) -> Doc {
        if let old = docs.first(where: { $0.untitled && $0.readOnlyReason != nil && $0.url.lastPathComponent == name }) { close(old) }
        let d = Doc(url: FileManager.default.temporaryDirectory.appendingPathComponent(name), text: text)
        d.untitled = true
        d.markReadOnly("a view, not a file")
        d.textView.delegate = self
        wire(d)
        docs.append(d)
        show(d)
        paint(d)
        return d
    }
}

extension EditorTextView {
    func setBlame(_ b: (line: Int, version: Int, text: String)?) {
        if b?.line == blame?.line, b?.text == blame?.text, b?.version == blame?.version { return }
        blame = b
        setNeedsDisplay(visibleRect)
    }

    /// After the end of the blamed line, dim. A line that shows a diagnostic message keeps that instead.
    func drawBlame(in rect: NSRect) {
        guard let b = blame, let d = doc, let lm = layoutManager, let font, b.line < d.starts.count else { return }
        let s = d.starts, ns = d.ns, o = textContainerOrigin
        let start = s[b.line]
        var end = b.line + 1 < s.count ? s[b.line + 1] : ns.length
        while end > start, ns.character(at: end - 1) == 10 || ns.character(at: end - 1) == 13 { end -= 1 }
        if let m = d.diagMarks(in: NSRange(location: start, length: max(1, end - start))).first?.value, m.severity <= 2 { return }
        let used = start < ns.length ? lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: max(start, end - 1)), effectiveRange: nil) : lm.extraLineFragmentUsedRect
        let x = (end > start ? used.maxX : used.minX) + o.x + d.charWidth * 4
        guard NSRect(x: x, y: used.minY + o.y, width: 2000, height: used.height).intersects(rect) else { return }
        let pal = Style.pal(effectiveAppearance)
        (b.text as NSString).draw(at: NSPoint(x: x, y: used.minY + o.y), withAttributes: [.font: font, .foregroundColor: pal.lineNo])
    }
}
