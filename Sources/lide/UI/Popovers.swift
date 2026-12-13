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

    /// Markdown-lite: code fences are dropped and their lines set in the mono font, "---" is a divider line,
    /// inline code is mono without its backticks, "**" is dropped. Everything else is plain text.
    static func render(_ text: String, _ p: Pal, dividerWidth: CGFloat) -> NSAttributedString {
        let body: [NSAttributedString.Key: Any] = [.font: Style.ui, .foregroundColor: p.text]
        let code: [NSAttributedString.Key: Any] = [.font: Style.mono, .foregroundColor: p.text]
        let out = NSMutableAttributedString()
        var fenced = false
        for raw in text.components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { fenced.toggle(); continue }
            if !fenced, t.count >= 3, let c = t.first, "-*_".contains(c), t.allSatisfy({ $0 == c }) {
                let att = NSTextAttachment()
                att.image = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { r in p.border.setFill(); r.fill(); return true }
                att.bounds = CGRect(x: 0, y: 3, width: dividerWidth, height: 1)
                out.append(NSAttributedString(attachment: att))
            } else if fenced {
                out.append(NSAttributedString(string: raw, attributes: code))
            } else {
                let clean = raw.replacingOccurrences(of: "**", with: "")
                for (i, seg) in clean.components(separatedBy: "`").enumerated() where !seg.isEmpty {
                    out.append(NSAttributedString(string: seg, attributes: i % 2 == 1 ? code : body))
                }
            }
            out.append(NSAttributedString(string: "\n", attributes: body))
        }
        while out.length > 0, out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return out
    }

    func set(_ text: String) {
        let p = pal
        let w = Self.maxWidth - 2 * Self.pad
        func measure(_ divider: CGFloat) -> NSSize {
            tv.textStorage?.setAttributedString(Self.render(text, p, dividerWidth: divider))
            tv.textContainer?.containerSize = NSSize(width: w, height: .greatestFiniteMagnitude)
            tv.layoutManager?.ensureLayout(for: tv.textContainer!)
            return tv.layoutManager!.usedRect(for: tv.textContainer!).size
        }
        let narrow = measure(1) // dividers take the width of the text, not the whole popover
        let used = measure(max(ceil(narrow.width), 40))
        let size = NSSize(width: min(ceil(used.width) + 2 * Self.pad + 2, Self.maxWidth), height: min(ceil(used.height) + 2 * Self.pad, Self.maxHeight))
        frame.size = size; needsLayout = true
    }

    func set(attributed a: NSAttributedString) {
        tv.textStorage?.setAttributedString(a)
        tv.textContainer?.containerSize = NSSize(width: Self.maxWidth - 2 * Self.pad, height: .greatestFiniteMagnitude)
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        let used = tv.layoutManager!.usedRect(for: tv.textContainer!).size
        frame.size = NSSize(width: min(ceil(used.width) + 2 * Self.pad + 2, Self.maxWidth), height: min(ceil(used.height) + 2 * Self.pad, Self.maxHeight))
        needsLayout = true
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
