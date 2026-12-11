import AppKit

// MARK: settings (UserDefaults). Defaults match VS Code: tab 4, spaces, detect indentation, guides on.

extension Prefs {
    private static var d: UserDefaults { .standard }
    private static func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }

    static var tabSize: Int {
        get { let v = d.integer(forKey: "tabSize"); return v > 0 ? v : 4 }
        set { d.set(newValue, forKey: "tabSize") }
    }
    static var lineHeight: Double {
        get { let v = d.double(forKey: "lineHeight"); return v > 0 ? v : 1.5 }
        set { d.set(newValue, forKey: "lineHeight") }
    }
    static var insertSpaces: Bool { get { bool("insertSpaces", true) } set { d.set(newValue, forKey: "insertSpaces") } }
    static var detectIndentation: Bool { get { bool("detectIndentation", true) } set { d.set(newValue, forKey: "detectIndentation") } }
    static var indentGuides: Bool { get { bool("indentGuides", true) } set { d.set(newValue, forKey: "indentGuides") } }
}

// MARK: indentation

enum Indent {
    /// Column reached after the characters in from..<to (a tab jumps to the next tab stop).
    static func column(_ s: NSString, from: Int, to: Int, tab: Int) -> Int {
        var col = 0
        for i in from..<to { col = s.character(at: i) == 9 ? col + tab - col % tab : col + 1 }
        return col
    }

    /// Leading whitespace of one line in columns; nil for a blank line.
    static func columns(_ s: NSString, line r: NSRange, tab: Int) -> Int? {
        var col = 0, i = r.location
        let end = min(NSMaxRange(r), r.location + 400) // ponytail: indents past 400 chars count as 400
        while i < end {
            switch s.character(at: i) {
            case 32: col += 1
            case 9: col += tab - col % tab
            case 10, 13: return nil
            default: return col
            }
            i += 1
        }
        return i == NSMaxRange(r) ? nil : col
    }

    /// Blank lines take the deeper of the nearest lines above and below, so guides run through them.
    static func fill(_ cols: [Int?]) -> [Int] {
        var below = [Int](repeating: 0, count: cols.count), next = 0
        for i in stride(from: cols.count - 1, through: 0, by: -1) { if let c = cols[i] { next = c }; below[i] = next }
        var above = 0
        return cols.indices.map { i in
            if let c = cols[i] { above = c; return c }
            return max(above, below[i])
        }
    }

    /// Tabs or spaces, and the space step, guessed from the first lines like VS Code; nil if nothing is indented.
    static func detect(_ s: NSString, tab: Int, maxLines: Int = 2000) -> (tabs: Bool, step: Int)? {
        var tabs = 0, spaces = 0, prev = 0, lines = 0, start = 0
        var steps: [Int: Int] = [:]
        while start < s.length && lines < maxLines {
            let r = s.lineRange(for: NSRange(location: start, length: 0))
            let c0 = s.character(at: r.location)
            if c0 == 9 { tabs += 1 } else if c0 == 32 { spaces += 1 }
            if c0 != 9, let c = columns(s, line: r, tab: tab) {
                let step = c - prev
                if step == 2 || step == 4 || step == 8 { steps[step, default: 0] += 1 } // " * " comment lines move by 1: ignored
                prev = c
            }
            start = NSMaxRange(r)
            lines += 1
        }
        if tabs > spaces { return (true, tab) }
        guard let best = steps.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }) else { return nil }
        return (false, best.key)
    }
}

/// The editor's text view: indent guides and diagnostic squiggles behind the text, plus the key and mouse hooks of EditorUI.swift.
final class EditorTextView: NSTextView {
    weak var doc: Doc?
    var onFinder: ((Int) -> Void)? // NSTextFinder.Action raw value of the menu item: Cmd-F, Cmd-G, Shift-Cmd-G
    var onKey: ((NSEvent) -> Bool)? // true = handled (completion keys, F12, Ctrl-Space, Esc)
    var onCmdClick: ((Int) -> Bool)? // character index under the pointer
    var onHover: ((Int?) -> Void)? // character under the pointer, nil when none
    private var hoverArea: NSTrackingArea?

    /// VS Code dark: editorIndentGuide.background; on a light editor the same line in black.
    var guideColor: NSColor { Style.pal(effectiveAppearance).dark ? NSColor(white: 1, alpha: 0.1) : NSColor(white: 0, alpha: 0.1) }

    override func performTextFinderAction(_ sender: Any?) {
        let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSControl)?.tag ?? 1
        if let f = onFinder { f(tag) } else { super.performTextFinderAction(sender) }
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSResponder.performTextFinderAction(_:)) { return onFinder != nil } // usesFindBar is off, so AppKit would grey these out
        return super.validateUserInterfaceItem(item)
    }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(NSResponder.performTextFinderAction(_:)) { return onFinder != nil }
        return super.validateMenuItem(item)
    }

    override func keyDown(with e: NSEvent) {
        if onKey?(e) == true { return }
        super.keyDown(with: e)
    }

    /// The character under the pointer, nil past the end of a line or below the text.
    func charIndex(at e: NSEvent) -> Int? {
        guard let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 else { return nil }
        let p = convert(e.locationInWindow, from: nil), o = textContainerOrigin
        let pt = NSPoint(x: p.x - o.x, y: p.y - o.y)
        var frac: CGFloat = 0
        let g = lm.glyphIndex(for: pt, in: tc, fractionOfDistanceThroughGlyph: &frac)
        guard g < lm.numberOfGlyphs, lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).contains(pt) else { return nil }
        return lm.characterIndexForGlyph(at: g)
    }

    override func mouseDown(with e: NSEvent) {
        if e.modifierFlags.contains(.command), let h = onCmdClick, let i = charIndex(at: e), h(i) { return }
        super.mouseDown(with: e)
    }
    override func mouseMoved(with e: NSEvent) { super.mouseMoved(with: e); onHover?(charIndex(at: e)) }
    override func mouseExited(with e: NSEvent) { super.mouseExited(with: e); onHover?(nil) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = hoverArea { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(a)
        hoverArea = a
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawSquiggles(in: rect)
        guard Prefs.indentGuides, let d = doc, let lm = layoutManager, let tc = textContainer else { return }
        let ns = d.ns
        guard ns.length > 0 else { return }
        let o = textContainerOrigin
        let chars = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc), actualGlyphRange: nil)
        let starts = d.starts
        let first = Doc.lineIndex(starts, chars.location), last = Doc.lineIndex(starts, NSMaxRange(chars))
        let lo = max(0, first - 50), hi = min(starts.count - 1, last + 50) // neighbors for blank lines at the edges
        let tab = Prefs.tabSize
        let cols = Indent.fill((lo...hi).map { i in
            let end = i + 1 < starts.count ? starts[i + 1] : ns.length
            return Indent.columns(ns, line: NSRange(location: starts[i], length: end - starts[i]), tab: tab)
        })
        let x0 = o.x + tc.lineFragmentPadding, step = max(1, d.indentStep)
        guideColor.setFill()
        for i in first...last where starts[i] < ns.length {
            let c = cols[i - lo]
            guard c > 0 else { continue }
            let lr = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: starts[i]), effectiveRange: nil)
            for col in stride(from: 0, to: c, by: step) {
                NSRect(x: (x0 + CGFloat(col) * d.charWidth).rounded(), y: lr.minY + o.y, width: 1, height: lr.height).fill()
            }
        }
    }

    /// A wavy line under every DiagMark run in view, in the severity color. The marks are temporary attributes, so they move with edits.
    private func drawSquiggles(in rect: NSRect) {
        guard let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 else { return }
        let o = textContainerOrigin
        let vis = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc), actualGlyphRange: nil)
        let pal = Style.pal(effectiveAppearance)
        var i = vis.location
        while i < NSMaxRange(vis) {
            var run = NSRange(location: 0, length: 0)
            let v = lm.temporaryAttribute(.lideDiag, atCharacterIndex: i, longestEffectiveRange: &run, in: vis)
            if let m = v as? DiagMark {
                pal.severity(m.severity).setStroke()
                let glyphs = lm.glyphRange(forCharacterRange: NSIntersectionRange(run, vis), actualCharacterRange: nil)
                lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { r, _ in
                    let y = r.maxY + o.y - 3, x0 = r.minX + o.x, x1 = r.maxX + o.x
                    let path = NSBezierPath()
                    path.lineWidth = 1
                    path.move(to: NSPoint(x: x0, y: y))
                    var x = x0, up = true
                    while x < x1 { x = min(x + 2, x1); path.line(to: NSPoint(x: x, y: y + (up ? -1.5 : 1.5))); up.toggle() }
                    path.stroke()
                }
            }
            i = max(NSMaxRange(run), i + 1)
        }
    }
}

// MARK: settings window (Cmd+,)

final class SettingsWindow: NSObject {
    var onChange: () -> Void = {}
    private var window: NSWindow?
    private let family = NSPopUpButton(), lineHeight = NSPopUpButton(), tab = NSPopUpButton(), icons = NSPopUpButton()
    private let size = NSTextField(), stepper = NSStepper()
    private let spaces = NSButton(checkboxWithTitle: "Insert spaces when pressing Tab", target: nil, action: nil)
    private let detect = NSButton(checkboxWithTitle: "Detect indentation from file", target: nil, action: nil)
    private let guides = NSButton(checkboxWithTitle: "Show indent guides", target: nil, action: nil)
    static let heights = ["1.2", "1.3", "1.4", "1.5", "1.6", "1.8", "2.0"]

    /// Fixed-width families only: column math, tab stops and guides assume one character width.
    static let families: [String] = {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        return Array(Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })).filter { !$0.hasPrefix(".") }.sorted()
    }()

    var windowNumber: Int { window?.windowNumber ?? 0 }

    func show() {
        if window == nil { build() }
        reload()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    /// Put the current values in the controls. Also called after Cmd+= etc. change them elsewhere.
    func reload() {
        guard window != nil else { return }
        let f = Prefs.font
        if family.itemTitles.contains(f.familyName ?? "") { family.selectItem(withTitle: f.familyName!) }
        stepper.integerValue = Int(f.pointSize)
        size.stringValue = "\(Int(f.pointSize))"
        lineHeight.selectItem(withTitle: Self.heights.first { Double($0) == Prefs.lineHeight } ?? "1.5")
        tab.selectItem(withTitle: "\(Prefs.tabSize)")
        spaces.state = Prefs.insertSpaces ? .on : .off
        detect.state = Prefs.detectIndentation ? .on : .off
        guides.state = Prefs.indentGuides ? .on : .off
        icons.selectItem(withTitle: Icons.theme.rawValue)
    }

    private func build() {
        family.addItems(withTitles: Self.families)
        lineHeight.addItems(withTitles: Self.heights)
        tab.addItems(withTitles: ["2", "4", "8"])
        icons.addItems(withTitles: IconTheme.allCases.map(\.rawValue))
        stepper.minValue = 8
        stepper.maxValue = 40
        size.alignment = .right
        size.widthAnchor.constraint(equalToConstant: 44).isActive = true
        for c in [family, lineHeight, tab, icons, size, stepper, spaces, detect, guides] as [NSControl] {
            c.target = self
            c.action = #selector(changed(_:))
        }
        func label(_ s: String) -> NSTextField { let l = NSTextField(labelWithString: s); l.alignment = .right; return l }
        let sizeRow = NSStackView(views: [size, stepper])
        let grid = NSGridView(views: [
            [label("Font family:"), family],
            [label("Font size:"), sizeRow],
            [label("Line height:"), lineHeight],
            [label("Tab size:"), tab],
            [NSGridCell.emptyContentView, spaces],
            [NSGridCell.emptyContentView, detect],
            [NSGridCell.emptyContentView, guides],
            [label("File icons:"), icons],
        ])
        grid.rowSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 320), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        w.title = "Settings"
        w.isReleasedWhenClosed = false
        w.contentView!.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: w.contentView!.topAnchor, constant: 20),
            grid.bottomAnchor.constraint(equalTo: w.contentView!.bottomAnchor, constant: -20),
            grid.leadingAnchor.constraint(equalTo: w.contentView!.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: w.contentView!.trailingAnchor, constant: -20),
        ])
        let fit = grid.fittingSize
        w.setContentSize(NSSize(width: fit.width + 40, height: fit.height + 40)) // no stretched rows
        window = w
    }

    @objc private func changed(_ sender: NSControl) {
        if sender === size { stepper.integerValue = min(40, max(8, size.integerValue)) }
        let pt = CGFloat(stepper.integerValue)
        size.stringValue = "\(Int(pt))"
        if let fam = family.titleOfSelectedItem, let f = NSFontManager.shared.font(withFamily: fam, traits: [], weight: 5, size: pt) {
            Prefs.font = f
        }
        Prefs.lineHeight = Double(lineHeight.titleOfSelectedItem ?? "1.5") ?? 1.5
        Prefs.tabSize = Int(tab.titleOfSelectedItem ?? "4") ?? 4
        Prefs.insertSpaces = spaces.state == .on
        Prefs.detectIndentation = detect.state == .on
        Prefs.indentGuides = guides.state == .on
        if let t = icons.titleOfSelectedItem.flatMap(IconTheme.init), t != Icons.theme { Icons.theme = t }
        onChange()
    }
}
