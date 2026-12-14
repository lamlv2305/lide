import AppKit

// Window chrome: unified title bar, split with a 1px border, row views, and the palette overlay.

/// Title bar strip under the traffic lights: project name and git branch, muted.
final class TitleBar: StyledView {
    static let height: CGFloat = 38 // the unified compact toolbar's height: AppKit centers the window buttons in it
    var project = "" { didSet { needsDisplay = true } } // ~/path of the folder, or "lide" on the home screen
    var file = "" { didSet { needsDisplay = true } } // the current document's name
    var branch = "" { didSet { needsDisplay = true } }
    override var mouseDownCanMoveWindow: Bool { true }

    override func draw(_ dirty: NSRect) {
        let p = pal, mid = Self.height / 2
        p.bar.setFill(); bounds.fill()
        line(bounds.height - 1, 0, bounds.width, p.border)
        var x: CGFloat = 84 // clear of the traffic lights
        if !branch.isEmpty {
            Style.symbol("arrow.triangle.branch", 11, p.muted)?.draw(in: NSRect(x: x, y: mid - 7, width: 14, height: 14)); x += 18
            x += Style.text(branch, x: x, midY: mid, font: Style.uiSmall, color: p.muted, maxW: 200) + Style.s16
        }
        // "main.swift — ~/code/lide" centered, like VS Code; pushed right when the branch would overlap
        let (font, sep) = (NSFont.systemFont(ofSize: 13), file.isEmpty || project.isEmpty ? "" : " — ")
        func w(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) }
        let total = w(file) + w(sep) + w(project)
        var tx = max(((bounds.width - total) / 2).rounded(), x)
        let maxX = bounds.width - Style.s12
        tx += Style.text(file, x: tx, midY: mid, font: font, color: p.text, maxW: max(maxX - tx, 0))
        Style.text(sep + project, x: tx, midY: mid, font: font, color: p.muted, maxW: max(maxX - tx, 0))
    }
    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { window?.zoom(nil) } else { super.mouseDown(with: e) }
    }
}

/// Thin split whose divider is the theme border.
final class ChromeSplit: NSSplitView {
    override var dividerColor: NSColor { Style.pal(effectiveAppearance).border }
    override var dividerThickness: CGFloat { 1 }
}

/// Title bar on top, project panel | editor in the middle, status bar at the bottom.
final class RootView: StyledView {
    let titleBar = TitleBar(), split = ChromeSplit(), status = StatusBar(), home = HomeView()
    override init(frame: NSRect) {
        super.init(frame: frame)
        split.isVertical = true
        split.dividerStyle = .thin
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0) // the panel keeps its width on resize
        home.isHidden = true
        for v in [split, home, titleBar, status] as [NSView] { addSubview(v) }
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }
    private var placed = false

    /// The home screen takes the place of the split.
    func setHome(_ on: Bool) { home.isHidden = !on; split.isHidden = on; needsLayout = true }

    var onDropFiles: (([URL]) -> Void)?
    static func fileURLs(_ pb: NSPasteboard) -> [URL] {
        pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { Self.fileURLs(s.draggingPasteboard).isEmpty ? [] : .copy }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { draggingEntered(s) }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        let urls = Self.fileURLs(s.draggingPasteboard)
        if !urls.isEmpty { onDropFiles?(urls) }
        return !urls.isEmpty
    }
    override func layout() {
        super.layout()
        let t = TitleBar.height, s = Style.statusH
        titleBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: t)
        status.frame = NSRect(x: 0, y: bounds.height - s, width: bounds.width, height: s)
        split.frame = NSRect(x: 0, y: t, width: bounds.width, height: max(bounds.height - t - s, 0))
        home.frame = split.frame
        if !placed && split.frame.width > 400 { placed = true; DispatchQueue.main.async { self.split.setPosition(260, ofDividerAt: 0) } }
    }
}

/// Row with a hover tint and a selected fill: rounded (search list, Settings sidebar) or flat (project tree).
final class StyledRowView: NSTableRowView {
    var hover = false { didSet { if hover != oldValue { needsDisplay = true } } }
    var flat = false // VS Code explorer: full-width rows, no rounding
    var subtle = false // Settings sidebar: a gray selected row (shadcn), not the theme's list selection
    private func shape() -> NSBezierPath { flat ? NSBezierPath(rect: bounds) : NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 4, yRadius: 4) }
    override var isEmphasized: Bool { get { false } set {} }
    private var pal: Pal { Style.pal(effectiveAppearance) }
    override func drawBackground(in r: NSRect) {
        guard hover, !isSelected else { return }
        pal.hover.setFill(); shape().fill()
    }
    override func drawSelection(in r: NSRect) {
        (subtle ? pal.border : pal.selectedRow).setFill(); shape().fill()
    }
}

/// Outline/table that tells its row views which row the mouse is on.
final class HoverOutline: NSOutlineView {
    private var hoverRow = -1
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { setHover(row(at: convert(e.locationInWindow, from: nil))) }
    override func mouseExited(with e: NSEvent) { setHover(-1) }
    private func setHover(_ r: Int) {
        guard r != hoverRow else { return }
        (rowView(atRow: hoverRow, makeIfNecessary: false) as? StyledRowView)?.hover = false
        hoverRow = r
        (rowView(atRow: r, makeIfNecessary: false) as? StyledRowView)?.hover = true
    }
}

/// Cmd-P / Shift-Cmd-P: one PalettePanel shown centered near the top of the root view.
final class PaletteHost {
    let panel = PalettePanel(frame: NSRect(x: 0, y: 0, width: PalettePanel.width, height: 80))
    private let catcher = Catcher()
    private weak var root: NSView?
    private weak var previous: NSResponder?
    private var onClose: ((Bool) -> Void)? // called once by whatever closes the palette; true = a row was picked
    var isOpen: Bool { panel.superview != nil }

    private final class Catcher: NSView {
        var onClick: () -> Void = {}
        override var isFlipped: Bool { true }
        override func mouseDown(with e: NSEvent) { onClick() }
    }

    init() {
        panel.onCancel = { [weak self] in self?.hide() }
        catcher.onClick = { [weak self] in self?.hide() }
    }

    /// items are shown as given unless a filter is set; onPick gets the index into the shown rows.
    /// onSelect: the highlighted row changed (index into shown). onClose(picked): every way out, after onPick when a row was picked. preselect: index into items.
    func show(in root: NSView, placeholder: String, items: [ListRow], filter: @escaping (String, [ListRow]) -> [ListRow] = fuzzyFilter,
              onQuery: ((String) -> Void)? = nil, onSelect: ((Int) -> Void)? = nil, onClose: ((Bool) -> Void)? = nil, preselect: Int? = nil,
              onPick: @escaping (Int) -> Void) {
        if isOpen { hide() }
        self.root = root
        previous = root.window?.firstResponder
        panel.placeholder = placeholder
        panel.filter = filter
        panel.onQuery = onQuery
        panel.onPick = { [weak self] i in self?.close(picked: true) { onPick(i) } } // hide first: the editor is key again when the action runs
        panel.onSelect = nil
        panel.reset()
        panel.items = items
        self.onClose = onClose
        catcher.frame = root.bounds
        catcher.autoresizingMask = [.width, .height]
        root.addSubview(catcher)
        root.addSubview(panel)
        panel.frame.origin = NSPoint(x: ((root.bounds.width - PalettePanel.width) / 2).rounded(), y: TitleBar.height + 40)
        panel.autoresizingMask = [.minXMargin, .maxXMargin]
        panel.focus()
        panel.onSelect = onSelect
        if let preselect { panel.select(preselect) }
    }

    func hide() { close(picked: false) }

    private func close(picked: Bool, then: () -> Void = {}) {
        let w = panel.window
        panel.removeFromSuperview(); catcher.removeFromSuperview()
        panel.onQuery = nil
        panel.onSelect = nil
        if let prev = previous as? NSView, prev.window != nil { w?.makeFirstResponder(prev) } else { w?.makeFirstResponder(nil) }
        let c = onClose
        onClose = nil
        then()
        c?(picked)
    }
}

extension NSMenu {
    /// Every actionable leaf as "Menu: Item", with its key hint, for the command palette.
    func commands(prefix: String = "") -> [(title: String, hint: String, item: NSMenuItem)] {
        var out: [(String, String, NSMenuItem)] = []
        for i in items where !i.isSeparatorItem && !i.title.isEmpty {
            let name = prefix.isEmpty ? i.title : prefix + ": " + i.title
            if let sub = i.submenu { out += sub.commands(prefix: prefix.isEmpty ? sub.title : name) }
            else if i.action != nil { out.append((name, i.keyHint, i)) }
        }
        return out
    }
}

extension NSMenuItem {
    var keyHint: String {
        guard !keyEquivalent.isEmpty else { return "" }
        let m = keyEquivalentModifierMask
        return (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "") + keyName
    }

    /// Arrows and F-keys are private-use characters in keyEquivalent: show them by name.
    private var keyName: String {
        guard let u = keyEquivalent.unicodeScalars.first?.value else { return "" }
        switch Int(u) {
        case NSUpArrowFunctionKey: return "↑"
        case NSDownArrowFunctionKey: return "↓"
        case NSLeftArrowFunctionKey: return "←"
        case NSRightArrowFunctionKey: return "→"
        case NSF1FunctionKey...NSF35FunctionKey: return "F\(Int(u) - NSF1FunctionKey + 1)"
        default: return keyEquivalent.uppercased()
        }
    }
}
