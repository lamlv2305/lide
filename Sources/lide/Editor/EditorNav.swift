import AppKit

// Go Back / Go Forward (Ctrl - / Ctrl Shift -, as in VS Code): every jump remembers where the caret was before it.

struct NavSpot: Equatable {
    let url: URL
    let offset: Int // ponytail: a plain offset, it drifts with edits above it; clamped when used
}

extension EditorArea {
    /// Call before a jump: the caret's spot goes on the back list and the forward list is cleared.
    func pushNav() {
        guard let d = current, d.viewer == nil else { return }
        let s = NavSpot(url: d.url, offset: d.textView.selectedRange().location)
        if ui.back.last != s { ui.back.append(s) }
        if ui.back.count > 50 { ui.back.removeFirst() }
        ui.forward = []
    }

    func goBack() { step(from: &ui.back, to: &ui.forward) }
    func goForward() { step(from: &ui.forward, to: &ui.back) }

    /// Pop the next spot that is not where the caret already is, and remember the caret on the other list.
    private func step(from: inout [NavSpot], to: inout [NavSpot]) {
        let here = current.flatMap { d in d.viewer == nil ? NavSpot(url: d.url, offset: d.textView.selectedRange().location) : nil }
        while let s = from.popLast() {
            if s == here { continue }
            if let here { to.append(here) }
            show(s)
            return
        }
        NSSound.beep()
    }

    /// Open the spot's file (again, if it was closed) and put the caret there, without a new history entry.
    private func show(_ s: NavSpot) {
        guard let d = docs.first(where: { sameFile($0.url, s.url) }) ?? open(s.url) else { return }
        if current !== d { show(d) }
        whenLoaded(d) { [weak d] in
            guard let d else { return }
            let r = NSRange(location: min(s.offset, d.ns.length), length: 0)
            d.textView.setSelectedRange(r)
            d.textView.scrollRangeToVisible(r)
            d.textView.window?.makeFirstResponder(d.textView)
        }
    }
}
