import AppKit

struct StatusInfo {
    var errors = 0, warnings = 0
    var line = 1, col = 1
    var lang = ""
    var lsp = ""
}

// Left: diagnostic counts. Right: line:col, language, LSP status.
final class StatusBar: StyledView {
    var info = StatusInfo() { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var onTrust: () -> Void = {} // click on "Restricted Mode - Trust"
    static let restricted = "Restricted"
    private var trustRect = NSRect.zero
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Style.statusH) }

    override func draw(_ dirty: NSRect) {
        let p = pal, f = Style.uiSmall, mid = bounds.midY
        p.bar.setFill(); bounds.fill()
        line(0, 0, bounds.width, p.border)
        var x = Style.s12
        for (sym, n, c) in [("xmark.circle", info.errors, p.error), ("exclamationmark.triangle", info.warnings, p.warn)] {
            Style.symbol(sym, 11, c)?.draw(in: NSRect(x: x, y: mid - 7, width: 14, height: 14)); x += 18
            x += Style.text("\(n)", x: x, midY: mid, font: f, color: p.text) + Style.s12
        }
        var r = bounds.width - Style.s12
        trustRect = .zero
        for (s, c) in [(info.lsp, p.muted), (info.lang, p.muted), ("\(info.line):\(info.col)", p.text)] where !s.isEmpty {
            if s == Self.restricted { // warning colored, clickable
                let label = "Restricted Mode - Trust", font = NSFont.systemFont(ofSize: 12, weight: .semibold)
                let w = Style.text(label, x: r, midY: mid, font: font, color: p.warn, right: true)
                trustRect = NSRect(x: r - w - 6, y: 0, width: w + 12, height: bounds.height)
                r -= w + Style.s16
            } else {
                r -= Style.text(s, x: r, midY: mid, font: f, color: c, right: true) + Style.s16
            }
        }
    }

    override func resetCursorRects() { if !trustRect.isEmpty { addCursorRect(trustRect, cursor: .pointingHand) } }
    override func mouseDown(with e: NSEvent) {
        if trustRect.contains(convert(e.locationInWindow, from: nil)) { onTrust() } else { super.mouseDown(with: e) }
    }
}
