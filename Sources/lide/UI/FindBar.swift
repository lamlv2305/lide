import AppKit

struct FindOptions: Equatable { var query = ""; var matchCase = false; var wholeWord = false; var regex = false }

// Small flat button: text or SF Symbol, optional toggle state.
final class FlatButton: StyledView {
    var title = "" { didSet { needsDisplay = true } }
    var symbol = "" { didSet { needsDisplay = true } }
    var isOn = false { didSet { needsDisplay = true } }
    var toggles = false
    var onClick: () -> Void = {}
    private var hovering = false

    override var acceptsFirstResponder: Bool { false }
    override func draw(_ dirty: NSRect) {
        let p = pal, r = bounds.insetBy(dx: 1, dy: 1)
        if isOn { p.searchMatch.setFill(); NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill() }
        else if hovering { p.hover.setFill(); NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill() }
        let c = isOn ? p.text : p.muted
        if !symbol.isEmpty, let img = Style.symbol(symbol, 11, c, weight: .semibold) {
            let s = img.size; img.draw(in: NSRect(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2, width: s.width, height: s.height))
        } else {
            let f = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
            let w = NSAttributedString(string: title, attributes: [.font: f]).size().width
            Style.text(title, x: bounds.midX - w / 2, midY: bounds.midY, font: f, color: c)
        }
    }
    override func mouseDown(with e: NSEvent) { if toggles { isOn.toggle() }; onClick() }
    override func mouseEntered(with e: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with e: NSEvent) { hovering = false; needsDisplay = true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
}

// Sits on top of the editor: query field with case/word/regex toggles, n/m count, prev/next, close.
final class FindBar: StyledView, NSTextFieldDelegate {
    var onChange: (FindOptions) -> Void = { _ in }
    var onNext: () -> Void = {}
    var onPrev: () -> Void = {}
    var onClose: () -> Void = {}
    private let field = NSTextField()
    private let toggles = [("Aa", "Match case"), ("ab", "Whole word"), (".*", "Regex")].map { t -> FlatButton in
        let b = FlatButton(); b.title = t.0; b.toggles = true; b.setAccessibilityLabel(t.1); return b
    }
    private let prev = FlatButton(), next = FlatButton(), close = FlatButton()
    private var count = ""
    private var fieldRect = NSRect.zero

    var options: FindOptions {
        FindOptions(query: field.stringValue, matchCase: toggles[0].isOn, wholeWord: toggles[1].isOn, regex: toggles[2].isOn)
    }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Style.findH) }

    func setCount(current: Int, total: Int) {
        count = field.stringValue.isEmpty ? "" : (total == 0 ? "No results" : "\(current) of \(total)"); needsDisplay = true
    }
    func focus() { window?.makeFirstResponder(field); field.selectText(nil) }
    func set(query: String) { field.stringValue = query }

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = Style.mono; field.delegate = self; field.placeholderString = "Find"; field.setAccessibilityLabel("Find")
        field.cell?.isScrollable = true; field.cell?.lineBreakMode = .byClipping
        addSubview(field)
        for b in toggles { b.onClick = { [weak self] in self?.changed() }; addSubview(b) }
        prev.symbol = "chevron.up"; next.symbol = "chevron.down"; close.symbol = "xmark"
        prev.setAccessibilityLabel("Previous match"); next.setAccessibilityLabel("Next match"); close.setAccessibilityLabel("Close")
        prev.onClick = { [weak self] in self?.onPrev() }; next.onClick = { [weak self] in self?.onNext() }; close.onClick = { [weak self] in self?.onClose() }
        for b in [prev, next, close] { addSubview(b) }
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func changed() { onChange(options) }

    override func restyle() {
        let p = pal
        field.textColor = p.text
        field.placeholderAttributedString = NSAttributedString(string: "Find", attributes: [.foregroundColor: p.placeholder, .font: Style.mono])
    }

    override func layout() {
        super.layout()
        let h = bounds.height, bs: CGFloat = 24, y = (h - bs) / 2
        var r = bounds.width - Style.s8
        close.frame = NSRect(x: r - bs, y: y, width: bs, height: bs); r -= bs + 2
        next.frame = NSRect(x: r - bs, y: y, width: bs, height: bs); r -= bs
        prev.frame = NSRect(x: r - bs, y: y, width: bs, height: bs); r -= bs + Style.s8 + 84 // count label
        fieldRect = NSRect(x: Style.s8, y: 5, width: max(r - Style.s8, 120), height: h - 10)
        var tx = fieldRect.maxX - Style.s4
        for b in toggles.reversed() { tx -= bs; b.frame = NSRect(x: tx, y: y, width: bs, height: bs) }
        field.frame = NSRect(x: fieldRect.minX + Style.s8, y: (h - 18) / 2, width: tx - fieldRect.minX - Style.s12, height: 18)
    }

    override func draw(_ dirty: NSRect) {
        let p = pal
        p.panel.setFill(); bounds.fill()
        line(bounds.height - 1, 0, bounds.width, p.border)
        (window?.firstResponder === field.currentEditor() ? p.focus : p.border).setStroke()
        p.bg.setFill()
        let pill = NSBezierPath(roundedRect: fieldRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        pill.fill(); pill.lineWidth = 1; pill.stroke()
        Style.text(count, x: prev.frame.minX - Style.s8, midY: bounds.midY, font: Style.uiSmall, color: p.muted, maxW: 80, right: true)
    }

    func controlTextDidChange(_ n: Notification) { changed() }
    func controlTextDidBeginEditing(_ n: Notification) { needsDisplay = true }
    func controlTextDidEndEditing(_ n: Notification) { needsDisplay = true }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)): NSApp?.currentEvent?.modifierFlags.contains(.shift) == true ? onPrev() : onNext()
        case #selector(NSResponder.cancelOperation(_:)): onClose()
        default: return false
        }
        return true
    }
}
