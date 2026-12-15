import AppKit

/// Tree-sitter state of one Doc. The first parse runs off the main thread on an immutable copy; edits and highlights run on main.
final class SyntaxState {
    var ts: TSDoc? // nil until the first parse is done
    var parsing = false
    var quick: TSDoc? // throwaway parse of the text up to the first screen, until the full parse lands
    var repaint: [NSRange] = [] // changed since the last paint, new coordinates
    var gen = 0 // bumped when the language changes: a parse started before is thrown away

    func reset() { ts = nil; quick = nil; repaint = []; parsing = false; gen += 1 }
}

extension Doc {
    var hasGrammar: Bool { lang?.pack.ts != nil && !large }

    /// Big file, first chunk showing: parse only the text up to the end of the first screen so it has colors at once.
    /// Not used for edits: the full parse replaces it.
    func quickSyntax() {
        guard let tl = lang?.pack.ts, !large, syntax.ts == nil, syntax.quick == nil else { return }
        let w = paintWindow(margin: 0)
        let ns = self.ns
        guard NSMaxRange(w) <= 100_000, NSMaxRange(w) < ns.length else { return }
        let cut = ns.lineRange(for: NSRange(location: NSMaxRange(w), length: 0)).upperBound
        syntax.quick = TSDoc(tl, text: ns.substring(with: NSRange(location: 0, length: cut)) as NSString)
    }

    /// Parse the whole text off main, then call done on main. If the text changed meanwhile, parse again.
    func startSyntax(done: @escaping () -> Void) {
        guard let tl = lang?.pack.ts, !large, !syntax.parsing, syntax.ts == nil else { return }
        syntax.parsing = true
        let t0 = Date()
        let snap = ns.copy() as! NSString
        trace("  syntax snapshot copy", since: t0)
        let mark = edits, gen = syntax.gen
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let t = TSDoc(tl, text: snap)
            DispatchQueue.main.async {
                let t1 = Date()
                defer { trace("  syntax hand-off on main", since: t1) }
                guard let self, !self.cancelled, gen == self.syntax.gen else { return }
                self.syntax.parsing = false
                if self.edits != mark { self.startSyntax(done: done); return }
                self.syntax.ts = t
                self.syntax.quick = nil
                done()
            }
        }
    }

    /// From didProcessEditing: range is the edited range in the new text.
    func syntaxEdited(_ range: NSRange, delta: Int) {
        guard let t = syntax.ts else { syntax.quick = nil; return } // an early edit makes the prefix tree stale: plain text until the full parse
        let old = NSRange(location: range.location, length: range.length - delta)
        let t0 = Date()
        syntax.repaint += t.edit(range: old, newLength: range.length, text: ns)
        trace("  syntax reparse", since: t0)
        syntax.repaint.append(range)
    }

    /// Ranges to repaint: what changed, snapped to lines, inside the viewport. Anything changed outside it forgets the painted window.
    func takeRepaint() -> [NSRange] {
        let ns = self.ns, view = visibleChars
        let seen = NSRange(location: max(0, view.location - 2000), length: view.length + 4000)
        var out: [NSRange] = []
        for r in syntax.repaint.sorted(by: { $0.location < $1.location }) {
            let r = NSIntersectionRange(NSRange(location: 0, length: ns.length), r)
            let lines = ns.lineRange(for: r)
            let inside = NSIntersectionRange(lines, seen)
            if inside.length == 0 && lines.length > 0 { painted = NSRange(location: 0, length: 0); continue }
            if let last = out.last, NSMaxRange(last) >= inside.location { out[out.count - 1] = NSUnionRange(last, inside) } else { out.append(inside) }
        }
        syntax.repaint = []
        return out
    }
}
