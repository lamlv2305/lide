import AppKit

struct TabItem { var title: String; var dirty = false; var icon: NSImage? }

// VS Code-style tabs: 35px, the active one in the editor bg with an accent line on top, its close button always shown.
final class TabBar: StyledView {
    var tabs: [TabItem] = [] { didSet { offset = min(offset, maxOffset); scrollToActive(); needsDisplay = true } }
    var active = 0 { didSet { scrollToActive(); needsDisplay = true } }
    var onSelect: (Int) -> Void = { _ in }
    var onClose: (Int) -> Void = { _ in }
    private var offset: CGFloat = 0
    private var hover = -1
    private var hoverClose = false
    private let font = Style.ui

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Style.tabH) }

    private func widths() -> [CGFloat] {
        tabs.map { t in min(max(ceil((t.title as NSString).size(withAttributes: [.font: font]).width) + 10 + 20 + 8 + 16 + 8, 80), 240) }
    }
    private func frames() -> [NSRect] {
        var x: CGFloat = -offset
        return widths().map { w in defer { x += w }; return NSRect(x: x, y: 0, width: w, height: Style.tabH) }
    }
    private var maxOffset: CGFloat { max(0, widths().reduce(0, +) - bounds.width) }
    private func closeRect(_ r: NSRect) -> NSRect { NSRect(x: r.maxX - 8 - 16, y: r.midY - 8, width: 16, height: 16) }

    private func scrollToActive() {
        let f = frames()
        guard active >= 0, active < f.count else { return }
        let r = f[active]
        if r.minX < 0 { offset += r.minX } else if r.maxX > bounds.width { offset += r.maxX - bounds.width }
        offset = min(max(offset, 0), maxOffset)
    }

    override func draw(_ dirty: NSRect) {
        let p = pal
        p.panel.setFill(); bounds.fill()
        let f = frames()
        for (i, t) in tabs.enumerated() {
            let r = f[i]
            guard r.maxX > 0, r.minX < bounds.width else { continue }
            let on = i == active
            (on ? p.bg : (i == hover ? p.hover : p.panel)).setFill(); r.fill()
            p.border.setFill(); NSRect(x: r.maxX - 1, y: 0, width: 1, height: r.height).fill()
            if on { p.accent.setFill(); NSRect(x: r.minX, y: 0, width: r.width - 1, height: 1).fill() }
            var x = r.minX + 10
            if let ic = t.icon { ic.draw(in: NSRect(x: x, y: r.midY - 8, width: 16, height: 16)); x += 20 }
            let cr = closeRect(r)
            Style.text(t.title, x: x, midY: r.midY, font: font, color: on ? p.text : p.muted, maxW: cr.minX - x - 4)
            if i == hover || (on && !t.dirty) {
                (i == hover && hoverClose ? p.selectedRow : .clear).setFill(); NSBezierPath(roundedRect: cr, xRadius: 4, yRadius: 4).fill()
                Style.symbol("xmark", 9, on ? p.text : p.muted, weight: .semibold)?.draw(in: cr.insetBy(dx: 3, dy: 3))
            } else if t.dirty {
                p.muted.setFill(); NSBezierPath(ovalIn: NSRect(x: cr.midX - 4, y: cr.midY - 4, width: 8, height: 8)).fill()
            }
        }
        if let last = f.last, last.maxX < bounds.width { // empty area right of the tabs
            p.border.setFill(); NSRect(x: max(last.maxX, 0), y: Style.tabH - 1, width: bounds.width - last.maxX, height: 1).fill()
        }
        for (i, r) in f.enumerated() where i != active && r.maxX > 0 { // bottom border under inactive tabs only
            p.border.setFill(); NSRect(x: max(r.minX, 0), y: r.maxY - 1, width: min(r.maxX, bounds.width) - max(r.minX, 0), height: 1).fill()
        }
        if tabs.isEmpty { p.border.setFill(); NSRect(x: 0, y: Style.tabH - 1, width: bounds.width, height: 1).fill() }
    }

    private func hit(_ e: NSEvent) -> (Int, Bool)? {
        let pt = convert(e.locationInWindow, from: nil)
        for (i, r) in frames().enumerated() where r.contains(pt) { return (i, closeRect(r).insetBy(dx: -2, dy: -4).contains(pt)) }
        return nil
    }
    override func mouseDown(with e: NSEvent) {
        guard let (i, close) = hit(e) else { return }
        if close { onClose(i) } else { onSelect(i) }
    }
    override func otherMouseUp(with e: NSEvent) { if e.buttonNumber == 2, let (i, _) = hit(e) { onClose(i) } }
    override func mouseMoved(with e: NSEvent) {
        let h = hit(e); let (i, c) = (h?.0 ?? -1, h?.1 ?? false)
        if i != hover || c != hoverClose { hover = i; hoverClose = c; needsDisplay = true }
    }
    override func mouseExited(with e: NSEvent) { hover = -1; hoverClose = false; needsDisplay = true }
    override func scrollWheel(with e: NSEvent) {
        let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? -e.scrollingDeltaX : -e.scrollingDeltaY
        offset = min(max(offset + d, 0), maxOffset); needsDisplay = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func layout() { super.layout(); offset = min(offset, maxOffset); scrollToActive() }
}
