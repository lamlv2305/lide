import AppKit

// shadcn-style controls for the Settings window, drawn in the theme's colors.
// ponytail: focus ring + Space / arrow keys only; add more keys if someone needs them.

/// Base: theme colors, a rounded focus ring, Space / arrows forwarded.
class ShadControl: NSControl {
    var pal: Pal { Style.pal(effectiveAppearance) }
    var radius: CGFloat { 6 }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill() }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    func fire() { sendAction(action, to: target); needsDisplay = true }
    static func text(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ c: NSColor, in r: NSRect) {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: c]
        let sz = (s as NSString).size(withAttributes: a)
        (s as NSString).draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2), withAttributes: a)
    }
}

/// On/off switch: 36x20 capsule.
final class Toggle: ShadControl {
    var isOn = false { didSet { needsDisplay = true; setAccessibilityValue(isOn) } }
    override var radius: CGFloat { 10 }
    convenience init(_ on: Bool, target: AnyObject?, action: Selector) {
        self.init(frame: NSRect(x: 0, y: 0, width: 36, height: 20))
        isOn = on; self.target = target; self.action = action
        setAccessibilityRole(.checkBox); setAccessibilityValue(on)
    }
    override var intrinsicContentSize: NSSize { NSSize(width: 36, height: 20) }
    override func draw(_ dirty: NSRect) {
        let p = pal
        let track = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9.5, yRadius: 9.5)
        (isOn ? p.text : p.border).setFill(); track.fill()
        if !isOn { p.placeholder.withAlphaComponent(0.5).setStroke(); track.stroke() } // off stays visible on a dark card
        (isOn ? p.bg : (p.dark ? p.muted : p.bg)).setFill()
        NSBezierPath(ovalIn: NSRect(x: isOn ? bounds.width - 18 : 2, y: 2, width: 16, height: 16)).fill()
    }
    override func mouseDown(with e: NSEvent) { toggle() }
    override func keyDown(with e: NSEvent) { if e.charactersIgnoringModifiers == " " { toggle() } else { super.keyDown(with: e) } }
    override func accessibilityPerformPress() -> Bool { toggle(); return true }
    private func toggle() { isOn.toggle(); fire() }
}

/// Segmented pick: a muted track, the picked segment raised.
final class Segments: ShadControl {
    let labels: [String]
    var selected: Int { didSet { needsDisplay = true } }
    private let w: CGFloat
    init(_ labels: [String], _ selected: Int, target: AnyObject?, action: Selector) {
        self.labels = labels; self.selected = selected
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13)]
        w = max(32, labels.map { ($0 as NSString).size(withAttributes: a).width + 20 }.max() ?? 32)
        super.init(frame: .zero)
        self.target = target; self.action = action
        setAccessibilityRole(.radioGroup)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(labels.count) * w + 6, height: 32) }
    private func seg(_ i: Int) -> NSRect { NSRect(x: 3 + CGFloat(i) * w, y: 3, width: w, height: bounds.height - 6) }
    override func draw(_ dirty: NSRect) {
        let p = pal
        p.border.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        for (i, l) in labels.enumerated() {
            let r = seg(i)
            if i == selected { p.bg.setFill(); NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill() }
            Self.text(l, 13, i == selected ? .medium : .regular, i == selected ? p.text : p.muted, in: r)
        }
    }
    override func mouseDown(with e: NSEvent) {
        let x = convert(e.locationInWindow, from: nil).x
        if let i = labels.indices.first(where: { seg($0).insetBy(dx: -1, dy: -3).contains(NSPoint(x: x, y: seg($0).midY)) }), i != selected { selected = i; fire() }
    }
    override func keyDown(with e: NSEvent) {
        switch e.specialKey {
        case .leftArrow? where selected > 0: selected -= 1; fire()
        case .rightArrow? where selected < labels.count - 1: selected += 1; fire()
        default: super.keyDown(with: e)
        }
    }
}

/// Number box: − value +.
final class NumberStepper: ShadControl {
    var value: Int { didSet { needsDisplay = true; setAccessibilityValue(value) } }
    let range: ClosedRange<Int>
    init(_ value: Int, _ range: ClosedRange<Int>, target: AnyObject?, action: Selector) {
        self.value = value; self.range = range
        super.init(frame: .zero)
        self.target = target; self.action = action
        setAccessibilityRole(.incrementor)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: 104, height: 30) }
    override func draw(_ dirty: NSRect) {
        let p = pal
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        p.bg.setFill(); box.fill(); p.border.setStroke(); box.stroke()
        p.border.setFill()
        NSRect(x: 30, y: 0, width: 1, height: bounds.height).fill()
        NSRect(x: bounds.width - 31, y: 0, width: 1, height: bounds.height).fill()
        Self.text("−", 14, .regular, value > range.lowerBound ? p.muted : p.placeholder, in: NSRect(x: 0, y: 0, width: 30, height: bounds.height))
        Self.text("\(value)", 13, .regular, p.text, in: NSRect(x: 30, y: 0, width: bounds.width - 60, height: bounds.height))
        Self.text("+", 14, .regular, value < range.upperBound ? p.muted : p.placeholder, in: NSRect(x: bounds.width - 30, y: 0, width: 30, height: bounds.height))
    }
    private func step(_ d: Int) { let v = min(max(value + d, range.lowerBound), range.upperBound); if v != value { value = v; fire() } }
    override func mouseDown(with e: NSEvent) {
        let x = convert(e.locationInWindow, from: nil).x
        if x < 30 { step(-1) } else if x > bounds.width - 30 { step(1) }
    }
    override func keyDown(with e: NSEvent) {
        switch e.specialKey {
        case .downArrow?, .leftArrow?: step(-1)
        case .upArrow?, .rightArrow?: step(1)
        default: super.keyDown(with: e)
        }
    }
    override func accessibilityPerformIncrement() -> Bool { step(1); return true }
    override func accessibilityPerformDecrement() -> Bool { step(-1); return true }
}

/// Pop-up drawn as an outline box with a chevron; the menu stays native.
final class SelectButton: NSPopUpButton {
    private var pal: Pal { Style.pal(effectiveAppearance) }
    override var intrinsicContentSize: NSSize {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13)]
        let w = itemTitles.map { ($0 as NSString).size(withAttributes: a).width }.max() ?? 60
        return NSSize(width: min(max(w + 44, 90), 220), height: 30)
    }
    override func draw(_ dirty: NSRect) {
        let p = pal
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        (isHighlighted ? p.hover : p.bg).setFill(); box.fill()
        (window?.firstResponder === self ? p.focus : p.border).setStroke(); box.stroke()
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: p.text]
        let t = (titleOfSelectedItem ?? "") as NSString
        let h = t.size(withAttributes: a).height
        t.draw(with: NSRect(x: 11, y: (bounds.height - h) / 2, width: bounds.width - 40, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: a)
        let c = NSBezierPath() // chevron down
        let (x, y) = (bounds.width - 18, bounds.midY - 2)
        c.move(to: NSPoint(x: x - 4, y: y)); c.line(to: NSPoint(x: x, y: y + 4)); c.line(to: NSPoint(x: x + 4, y: y))
        c.lineWidth = 1.5; c.lineCapStyle = .round; c.lineJoinStyle = .round
        p.muted.setStroke(); c.stroke()
    }
    override var isFlipped: Bool { true }
}

/// Outline button (shadcn "outline" variant).
final class OutlineButton: NSButton {
    private var pal: Pal { Style.pal(effectiveAppearance) }
    convenience init(_ title: String, target: AnyObject?, action: Selector) {
        self.init(frame: .zero)
        self.title = title; self.target = target; self.action = action
        isBordered = false; bezelStyle = .regularSquare; setButtonType(.momentaryPushIn)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    override var intrinsicContentSize: NSSize {
        let w = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width
        return NSSize(width: ceil(w) + 24, height: 30)
    }
    override func draw(_ dirty: NSRect) {
        let p = pal
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        (isHighlighted ? p.hover : p.bg).setFill(); box.fill()
        p.border.setStroke(); box.stroke()
        ShadControl.text(title, 13, .medium, p.text, in: bounds)
    }
    override var isFlipped: Bool { true }
}
