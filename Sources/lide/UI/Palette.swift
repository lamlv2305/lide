import AppKit

struct ListRow {
    var title: String
    var subtitle = ""
    var hint = ""            // right-aligned, muted (key hint or detail)
    var icon: NSImage? = nil
    var dot: NSColor? = nil  // completion kind color
    var matches: [Int] = []  // character offsets in title to emphasize
    var tag = 0              // the caller's index: survives filtering and sorting
}

// Drawn list shared by the palette and the completion popup. Only visible rows are drawn.
final class ListView: StyledView {
    var rows: [ListRow] = [] { didSet { selected = rows.isEmpty ? -1 : 0; frame.size.height = CGFloat(rows.count) * Style.rowH; needsDisplay = true } }
    var selected = -1 { didSet { needsDisplay = true; if selected >= 0 { scrollToVisible(NSRect(x: 0, y: CGFloat(selected) * Style.rowH, width: 1, height: Style.rowH)); onSelect?(selected) } } }
    var titleFont = Style.ui
    var onPick: (Int) -> Void = { _ in }
    var onSelect: ((Int) -> Void)?

    func move(_ d: Int) { guard !rows.isEmpty else { return }; selected = min(max(selected + d, 0), rows.count - 1) }
    func pick() { if selected >= 0 { onPick(selected) } }

    override func draw(_ dirty: NSRect) {
        let p = pal
        let lo = max(0, Int(dirty.minY / Style.rowH)), hi = min(rows.count, Int(dirty.maxY / Style.rowH) + 1)
        guard lo < hi else { return }
        for i in lo..<hi {
            let row = rows[i], r = NSRect(x: 4, y: CGFloat(i) * Style.rowH, width: bounds.width - 8, height: Style.rowH)
            if i == selected { p.selectedRow.setFill(); NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill() }
            var x = r.minX + Style.s8, right = r.maxX - Style.s8
            if let c = row.dot { c.setFill(); NSBezierPath(ovalIn: NSRect(x: x, y: r.midY - 4, width: 8, height: 8)).fill(); x += 16 }
            if let ic = row.icon { ic.draw(in: NSRect(x: x, y: r.midY - 8, width: 16, height: 16)); x += 24 }
            let sub = i == selected ? p.text : p.muted // muted on the selected row is under 4.5:1
            if !row.hint.isEmpty { right -= Style.text(row.hint, x: right, midY: r.midY, font: Style.uiSmall, color: sub, right: true) + Style.s12 }
            let tw = drawTitle(row, x: x, midY: r.midY, maxW: right - x, p)
            if !row.subtitle.isEmpty { Style.text(row.subtitle, x: x + tw + Style.s8, midY: r.midY, font: Style.ui, color: sub, maxW: right - x - tw - Style.s8) }
        }
    }

    private func drawTitle(_ row: ListRow, x: CGFloat, midY: CGFloat, maxW: CGFloat, _ p: Pal) -> CGFloat {
        if row.matches.isEmpty { return Style.text(row.title, x: x, midY: midY, font: titleFont, color: p.text, maxW: maxW) }
        let s = NSMutableAttributedString(string: row.title, attributes: [.font: titleFont, .foregroundColor: p.text])
        let bold = NSFont.systemFont(ofSize: titleFont.pointSize, weight: .semibold)
        let ns = row.title as NSString
        for m in row.matches where m < ns.length { s.addAttributes([.foregroundColor: p.accent, .font: titleFont.fontDescriptor.symbolicTraits.contains(.monoSpace) ? titleFont : bold], range: NSRange(location: m, length: 1)) }
        let sz = s.size(), w = min(ceil(sz.width), maxW)
        s.draw(with: NSRect(x: x, y: midY - sz.height / 2, width: w, height: ceil(sz.height)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        return w
    }

    override func mouseDown(with e: NSEvent) {
        let i = Int(convert(e.locationInWindow, from: nil).y / Style.rowH)
        if i >= 0, i < rows.count { selected = i; onPick(i) }
    }
}

// Default fuzzy filter: in-order subsequence, earlier and tighter matches rank higher.
func fuzzyFilter(_ q: String, _ rows: [ListRow]) -> [ListRow] {
    if q.isEmpty { return rows }
    let needle = Array(q.lowercased())
    var out: [(Int, ListRow)] = []
    for var r in rows {
        let hay = Array(r.title.lowercased()); var j = 0, score = 0, last = -1; var m: [Int] = []
        for (i, ch) in hay.enumerated() where j < needle.count && ch == needle[j] {
            score += (last >= 0 ? i - last - 1 : i); last = i; j += 1; m.append(i)
        }
        if j == needle.count { r.matches = m; out.append((score, r)) }
    }
    return out.sorted { $0.0 < $1.0 }.map { $0.1 }
}

// Cmd-P files / Shift-Cmd-P commands. Centered near the top by the owner; size via preferredSize.
final class PalettePanel: StyledView, NSTextFieldDelegate {
    var items: [ListRow] = [] { didSet { refilter() } }
    var filter: (String, [ListRow]) -> [ListRow] = fuzzyFilter
    var onPick: (Int) -> Void = { _ in }   // index into the filtered list
    var onCancel: () -> Void = {}
    var onSelect: ((Int) -> Void)? { get { list.onSelect } set { list.onSelect = newValue } } // the highlighted row changed (keys, mouse, or a new filter); index into shown
    var onQuery: ((String) -> Void)?       // typed text changed; lets an owner rank off main and set items
    var placeholder = "Search…" { didSet { restyle() } }
    private(set) var shown: [ListRow] = []
    private let field = NSTextField()
    private let list = ListView()
    private let scroll = NSScrollView()
    static let width: CGFloat = 560, fieldH: CGFloat = 44, maxRows = 8

    var query: String { field.stringValue }
    var selected: Int { list.selected }
    var preferredSize: NSSize { NSSize(width: Self.width, height: Self.fieldH + 1 + max(CGFloat(min(shown.count, Self.maxRows)), 1) * Style.rowH + 8) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.cornerRadius = 8; layer?.borderWidth = 1; layer?.masksToBounds = false
        layer?.shadowOpacity = 0.35; layer?.shadowRadius = 16; layer?.shadowOffset = CGSize(width: 0, height: -6)
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none; field.font = NSFont.systemFont(ofSize: 15)
        field.delegate = self; field.setAccessibilityLabel("Search")
        scroll.documentView = list; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay
        list.frame = NSRect(x: 0, y: 0, width: Self.width, height: 0)
        list.onPick = { [weak self] i in self?.onPick(i) }
        addSubview(field); addSubview(scroll)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    func focus() { window?.makeFirstResponder(field) }
    func select(_ i: Int) { list.selected = i }
    func reset(query: String = "", selectAll: Bool = false) {
        field.stringValue = query; refilter()
        if selectAll { field.currentEditor()?.selectAll(nil) } // typing replaces it
    }

    private func refilter() {
        shown = filter(field.stringValue, items); list.rows = shown
        frame.size = preferredSize; needsLayout = true; needsDisplay = true
    }

    override func restyle() {
        let p = pal
        layer?.backgroundColor = p.panel.cgColor; layer?.borderColor = p.border.cgColor
        field.textColor = p.text
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.foregroundColor: p.placeholder, .font: field.font!])
    }

    override func layout() {
        super.layout()
        field.frame = NSRect(x: Style.s16, y: (Self.fieldH - 20) / 2, width: bounds.width - 2 * Style.s16, height: 20)
        scroll.frame = NSRect(x: 0, y: Self.fieldH + 1 + 4, width: bounds.width, height: max(bounds.height - Self.fieldH - 1 - 8, 0))
        list.frame.size.width = scroll.contentSize.width // legacy scrollers take width from the clip
    }

    override func draw(_ dirty: NSRect) {
        let p = pal
        line(Self.fieldH, 0, bounds.width, p.border)
        if shown.isEmpty { Style.text("No results", x: Style.s16, midY: Self.fieldH + 1 + Style.rowH / 2 + 4, font: Style.ui, color: p.muted) }
    }

    func controlTextDidChange(_ n: Notification) { refilter(); onQuery?(field.stringValue) }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveUp(_:)): list.move(-1)
        case #selector(NSResponder.moveDown(_:)): list.move(1)
        case #selector(NSResponder.insertNewline(_:)): list.pick()
        case #selector(NSResponder.cancelOperation(_:)): onCancel()
        default: return false
        }
        return true
    }
}
