import AppKit

/// shadcn-style card: rounded, 1px border, rows split by thin lines, theme colors.
final class SettingsCard: StyledView {
    let rowCount: Int
    init(_ rows: [NSView]) {
        rowCount = rows.count
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        for (i, r) in rows.enumerated() {
            if i > 0 {
                let line = SettingsLine()
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            r.translatesAutoresizingMaskIntoConstraints = false
            let pad = NSView()
            pad.addSubview(r)
            NSLayoutConstraint.activate([
                r.topAnchor.constraint(equalTo: pad.topAnchor, constant: 14), r.bottomAnchor.constraint(equalTo: pad.bottomAnchor, constant: -14),
                r.leadingAnchor.constraint(equalTo: pad.leadingAnchor, constant: 16), r.trailingAnchor.constraint(equalTo: pad.trailingAnchor, constant: -16),
            ])
            stack.addArrangedSubview(pad)
            pad.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func restyle() { layer?.backgroundColor = pal.bg.cgColor; layer?.borderColor = pal.border.cgColor }
}

final class SettingsLine: StyledView {
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 1) }
    override func draw(_ dirty: NSRect) { pal.borderVariant.setFill(); bounds.fill() }
}

/// Window background: the panel color, a border right of the sidebar.
final class SettingsBackground: StyledView {
    var sidebarWidth: CGFloat = 200
    override func draw(_ dirty: NSRect) {
        let p = pal
        p.panel.setFill(); bounds.fill() // cards sit on it in the editor bg
        p.border.setFill(); NSRect(x: sidebarWidth, y: 0, width: 1, height: bounds.height).fill()
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

extension NSLayoutConstraint {
    func withPriority(_ p: NSLayoutConstraint.Priority) -> NSLayoutConstraint { priority = p; return self }
}
