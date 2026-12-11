import AppKit

// Rounded bordered container used by the popovers.
class CardView: StyledView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.cornerRadius = 6; layer?.borderWidth = 1
        layer?.shadowOpacity = 0.3; layer?.shadowRadius = 10; layer?.shadowOffset = CGSize(width: 0, height: -4)
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func restyle() { layer?.backgroundColor = pal.panel.cgColor; layer?.borderColor = pal.border.cgColor }
}

// LSP hover: scrollable text, 6px radius, bounded size.
final class HoverPopover: CardView {
    private let scroll = NSScrollView()
    private let tv = NSTextView()
    static let maxWidth: CGFloat = 480, maxHeight: CGFloat = 280, pad: CGFloat = 10

    // Plain text; the owner may pass richer attributed text later.
    func set(_ text: String) {
        let p = pal
        tv.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [.font: Style.ui, .foregroundColor: p.text]))
        let w = Self.maxWidth - 2 * Self.pad
        tv.textContainer?.containerSize = NSSize(width: w, height: .greatestFiniteMagnitude)
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        let used = tv.layoutManager!.usedRect(for: tv.textContainer!).size
        let size = NSSize(width: min(ceil(used.width) + 2 * Self.pad + 2, Self.maxWidth), height: min(ceil(used.height) + 2 * Self.pad, Self.maxHeight))
        frame.size = size; needsLayout = true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        tv.isEditable = false; tv.isSelectable = true; tv.drawsBackground = false
        tv.textContainerInset = .zero; tv.textContainer?.lineFragmentPadding = 0
        tv.isVerticallyResizable = true; tv.textContainer?.widthTracksTextView = false
        scroll.documentView = tv; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        scroll.frame = bounds.insetBy(dx: Self.pad, dy: Self.pad)
        tv.frame.size.width = scroll.frame.width
    }
}

// Completion popup: kind dot + label + muted detail, at most 10 rows visible. Keys come from the editor.
final class CompletionList: CardView {
    private let list = ListView()
    private let scroll = NSScrollView()
    static let maxRows = 10, width: CGFloat = 380
    var onPick: (Int) -> Void { get { list.onPick } set { list.onPick = newValue } }
    var selected: Int { list.selected }

    func set(_ rows: [ListRow]) {
        list.rows = rows
        frame.size = NSSize(width: Self.width, height: CGFloat(min(rows.count, Self.maxRows)) * Style.rowH + 8)
        needsLayout = true
    }
    func move(_ d: Int) { list.move(d) }
    func pick() { list.pick() }

    override init(frame: NSRect) {
        super.init(frame: frame)
        list.titleFont = Style.mono
        scroll.documentView = list; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); scroll.frame = bounds.insetBy(dx: 0, dy: 4); list.frame.size.width = bounds.width }
}
