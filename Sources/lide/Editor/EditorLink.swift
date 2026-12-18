import AppKit

// Cmd held over a name: underline it and show the hand, like a link, once the server says it has a definition. Cmd-click then goes there.

extension Doc {
    /// The word around character i, nil when i is not in a word or the file has no language server to ask.
    func linkWord(at i: Int) -> NSRange? {
        guard lsp != nil, isWordChar(at: i) else { return nil }
        var e = i
        while isWordChar(at: e) { e += 1 }
        let s = wordStart(i)
        return NSRange(location: s, length: e - s)
    }
}

extension EditorTextView {
    /// Underline the word under the pointer while cmd is held and the server has a definition for it; clear it otherwise.
    /// One question per word and text version: the answer is kept in linkProbe, and a newer word cancels an older question.
    func updateLink(cmd: Bool) {
        let wp = window?.mouseLocationOutsideOfEventStream ?? .zero
        let inside = visibleRect.contains(convert(wp, from: nil))
        let word = cmd && inside ? charIndex(atWindowPoint: wp).flatMap { doc?.linkWord(at: $0) } : nil
        var r: NSRange?
        if let word, let d = doc {
            if let p = linkProbe, p.range == word, p.version == d.version { r = p.ok == true ? word : nil }
            else { probeLink(word, d) }
        }
        if r != linkRange, let lm = layoutManager {
            let len = textStorage?.length ?? 0
            if let old = linkRange { lm.removeTemporaryAttribute(.underlineStyle, forCharacterRange: NSIntersectionRange(old, NSRange(location: 0, length: len))) }
            if let r { lm.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, forCharacterRange: r) }
            linkRange = r
        }
        if r != nil { NSCursor.pointingHand.set() } else if inside { NSCursor.iBeam.set() }
    }

    private func probeLink(_ word: NSRange, _ d: Doc) {
        let ver = d.version
        linkProbe = (word, ver, nil)
        let p = d.position(word.location)
        d.lsp?.definition(url: d.url, line: p["line"] ?? 0, col: p["character"] ?? 0, kind: "link") { [weak self] locs in
            guard let self, let probe = self.linkProbe, probe.range == word, probe.version == ver else { return }
            self.linkProbe = (word, ver, !locs.isEmpty)
            self.updateLink(cmd: NSEvent.modifierFlags.contains(.command))
        }
    }
}
