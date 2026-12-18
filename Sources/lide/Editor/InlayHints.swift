import AppKit

// Inlay hints (textDocument/inlayHint): parameter names and types shown inside the code. The room for a hint is a .kern on the
// character before it, a real text attribute, so layout makes the gap and the gap moves with edits. The label rides along on the
// same character as .lideHint. Neither is an edit: no undo step, no dirty tab, nothing sent to the server, nothing saved.

extension NSAttributedString.Key { static let lideHint = NSAttributedString.Key("lide.inlayHint") }

final class HintMark: NSObject {
    let label: String
    let width: CGFloat // the whole gap
    let padLeft: CGFloat
    init(_ label: String, width: CGFloat, padLeft: CGFloat) { self.label = label; self.width = width; self.padLeft = padLeft }
}

struct LSPInlayHint: Equatable {
    let pos: LSPPosition
    let label: String
    let padLeft: Bool
    let padRight: Bool
}

extension Prefs {
    static var inlayHints: Bool {
        get { UserDefaults.standard.object(forKey: "inlayHints") as? Bool ?? false } // off by default: View > Inlay Hints
        set { UserDefaults.standard.set(newValue, forKey: "inlayHints") }
    }
}

extension LSPDecode {
    /// InlayHint[] | null. A label is a string or parts with a value each; line breaks become spaces.
    static func inlayHints(_ v: Any?) -> [LSPInlayHint] {
        (v as? [[String: Any]] ?? []).compactMap { h in
            guard let p = position(h["position"]) else { return nil }
            let label = h["label"] as? String ?? (h["label"] as? [[String: Any]])?.compactMap { $0["value"] as? String }.joined() ?? ""
            guard !label.isEmpty else { return nil }
            return LSPInlayHint(pos: p, label: label.replacingOccurrences(of: "\n", with: " "), padLeft: h["paddingLeft"] as? Bool ?? false,
                                padRight: h["paddingRight"] as? Bool ?? false)
        }
    }
}

extension Doc {
    static var hintFont: NSFont { NSFontManager.shared.convert(Prefs.font, toSize: (Prefs.font.pointSize * 0.9).rounded()) }

    /// The hints for window: old gaps in it go, these come. A hint at the very start of a line has no character before it: skipped.
    func setHints(_ hints: [LSPInlayHint], in window: NSRange) {
        guard let tv = textView as? EditorTextView, let ts = textView.textStorage else { return }
        let ns = self.ns, window = NSIntersectionRange(window, NSRange(location: 0, length: ns.length))
        var at: [Int: (label: String, l: Bool, r: Bool)] = [:]
        for h in hints {
            let o = offset(line: h.pos.line, col: h.pos.col)
            guard o > window.location, o <= NSMaxRange(window), ns.character(at: o - 1) != 10, ns.character(at: o - 1) != 13, !isHidden(o - 1) else { continue } // folded: no gap
            if let old = at[o] { at[o] = (old.label + " " + h.label, old.l, h.padRight) } else { at[o] = (h.label, h.padLeft, h.padRight) }
        }
        let font = Doc.hintFont, pad = charWidth * 0.5, inset = charWidth * 0.3
        ts.beginEditing()
        ts.removeAttribute(.kern, range: window)
        ts.removeAttribute(.lideHint, range: window)
        var perLine: [Int: CGFloat] = [:]
        let s = starts
        for (o, h) in at {
            let left = h.l ? pad : 0
            let w = ((h.label as NSString).size(withAttributes: [.font: font]).width + 2 * inset + left + (h.r ? pad : 0)).rounded(.up)
            ts.addAttributes([.kern: w, .lideHint: HintMark(h.label, width: w, padLeft: left)], range: NSRange(location: o - 1, length: 1))
            perLine[Doc.lineIndex(s, o), default: 0] += w
        }
        ts.endEditing()
        if !at.isEmpty { hasHints = true }
        tv.hintWindow = window
        let room = perLine.values.max() ?? 0
        if room > tv.hintRoom { tv.hintRoom = room; fitWidth() } // ponytail: grows, never shrinks, like widestLine
        tv.needsDisplay = true
    }

    /// Typed, pasted or server text takes its attributes from the character before it: never a hint's.
    func textStorage(_ ts: NSTextStorage, willProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters), range.length > 0, !loading, hasHints else { return }
        ts.removeAttribute(.kern, range: range)
        ts.removeAttribute(.lideHint, range: range)
    }
}

extension EditorArea {
    /// Ask for the hints around the screen; the answer is dropped if the text changed meanwhile.
    func hintsSoon(_ d: Doc) {
        guard let tv = d.textView as? EditorTextView else { return }
        guard Prefs.inlayHints, d.loaded, !d.large, d.readOnlyReason == nil, let c = d.lsp, c.supports("inlayHintProvider") else {
            if d.hasHints { d.setHints([], in: NSRange(location: 0, length: d.ns.length)); d.hasHints = false }
            return
        }
        let w = d.paintWindow(margin: 5000), ver = d.version
        let a = d.position(w.location), b = d.position(NSMaxRange(w))
        let r = LSPRange(start: LSPPosition(line: a["line"] ?? 0, col: a["character"] ?? 0), end: LSPPosition(line: b["line"] ?? 0, col: b["character"] ?? 0))
        c.inlayHints(url: d.url, range: r) { [weak d] hs in
            guard let d, d.version == ver else { return }
            d.setHints(hs, in: w)
        }
    }

    func inlayHintsChanged() { docs.forEach(hintsSoon) }
}

extension EditorTextView {
    /// Each label in its gap: a soft box with the text in the line number color, a little smaller than the code.
    func drawHints(in rect: NSRect) {
        guard let d = doc, d.hasHints, let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 else { return }
        let o = textContainerOrigin
        let vis = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc), actualGlyphRange: nil)
        let pal = Style.pal(effectiveAppearance), font = Doc.hintFont
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: pal.lineNo]
        let box = NSColor(white: pal.dark ? 1 : 0, alpha: 0.06)
        ts.enumerateAttribute(.lideHint, in: vis) { v, r, _ in
            guard let m = v as? HintMark, !d.isHidden(r.location) else { return }
            let g = lm.glyphIndexForCharacter(at: r.location)
            let end = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).maxX // the glyph's advance plus the gap
            let lf = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let label = m.label as NSString, size = label.size(withAttributes: attrs)
            let x = end - m.width + m.padLeft + o.x
            let bg = NSRect(x: x, y: lf.minY + o.y + (lf.height - size.height) / 2 - 1, width: size.width + 2 * d.charWidth * 0.3, height: size.height + 2)
            box.setFill()
            NSBezierPath(roundedRect: bg, xRadius: 3, yRadius: 3).fill()
            label.draw(at: NSPoint(x: bg.minX + (bg.width - size.width) / 2, y: bg.minY + 1), withAttributes: attrs)
        }
    }
}
