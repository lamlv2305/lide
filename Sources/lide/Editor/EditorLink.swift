import AppKit

// Cmd held over a name: underline it and show the hand, like a link. Cmd-click then goes to its definition.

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
    /// Underline the word under the pointer while cmd is held; clear it otherwise.
    /// ponytail: underlines any word, without asking the server first whether it has a definition.
    func updateLink(cmd: Bool) {
        let wp = window?.mouseLocationOutsideOfEventStream ?? .zero
        let inside = visibleRect.contains(convert(wp, from: nil))
        let r = cmd && inside ? charIndex(atWindowPoint: wp).flatMap { doc?.linkWord(at: $0) } : nil
        if r != linkRange, let lm = layoutManager {
            let len = textStorage?.length ?? 0
            if let old = linkRange { lm.removeTemporaryAttribute(.underlineStyle, forCharacterRange: NSIntersectionRange(old, NSRange(location: 0, length: len))) }
            if let r { lm.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, forCharacterRange: r) }
            linkRange = r
        }
        if r != nil { NSCursor.pointingHand.set() } else if inside { NSCursor.iBeam.set() }
    }
}
