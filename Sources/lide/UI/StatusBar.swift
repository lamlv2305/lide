import AppKit

struct StatusInfo {
    enum LSPLook { case none, ready, busy, bad }
    var errors = 0, warnings = 0
    var line = 1, col = 1
    var lang = ""
    var lsp = ""
    var lspLook = LSPLook.none
    var selected = 0, cursors = 1 // selected characters, number of selections
    var indent = "" // "Spaces: 4" or "Tab Size: 4"
    var encoding = "", eol = ""

    var position: String {
        let base = "Ln \(line), Col \(col)"
        if cursors > 1 { return base + " (\(cursors) selections)" }
        return selected > 0 ? base + " (\(selected) selected)" : base
    }
}

// Left: diagnostic counts. Right, like VS Code: position, indentation, encoding, line endings, language, LSP status.
final class StatusBar: StyledView {
    var info = StatusInfo() { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var note = "" { didSet { needsDisplay = true } } // a short message in the middle, cleared by flash()
    var branch = "" { didSet { needsDisplay = true } } // git branch, first on the left like VS Code
    var onTrust: () -> Void = {} // click on "Restricted Mode - Trust"
    enum Click { case position, indent, eol, lsp }
    var onClick: (Click) -> NSMenu? = { _ in nil } // a menu to pop up under the item, or nil when the owner handled it
    static let restricted = "Restricted"
    private var trustRect = NSRect.zero
    private var clickRects: [(NSRect, Click)] = []
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Style.statusH) }

    private struct Item { var text: String; var color: NSColor; var font: NSFont; var icon: NSImage? = nil; var drop = 0; var trust = false; var click: Click? = nil } // drop: higher goes first when narrow

    private func items(_ p: Pal) -> [Item] {
        let f = Style.uiSmall
        var lsp = Item(text: info.lsp, color: p.muted, font: f, click: .lsp)
        if info.lsp == Self.restricted {
            lsp = Item(text: "Restricted Mode - Trust", color: p.warn, font: .systemFont(ofSize: 12, weight: .semibold), trust: true)
        } else {
            switch info.lspLook {
            case .none: break
            case .ready: lsp.icon = Style.symbol("checkmark", 10, p.muted, weight: .semibold)
            case .busy: lsp.icon = Style.symbol("arrow.triangle.2.circlepath", 10, p.muted)
            case .bad: lsp.icon = Style.symbol("exclamationmark.triangle", 10, p.warn); lsp.color = p.warn
            }
        }
        // left to right as drawn
        return [
            Item(text: info.position, color: p.text, font: f, click: .position),
            Item(text: info.indent, color: p.muted, font: f, drop: 1, click: .indent),
            Item(text: info.encoding, color: p.muted, font: f, drop: 3),
            Item(text: info.eol, color: p.muted, font: f, drop: 2, click: .eol),
            Item(text: info.lang, color: p.muted, font: f, click: .lsp),
            lsp,
        ].filter { !$0.text.isEmpty }
    }

    func flash(_ s: String, for seconds: Double = 3) {
        note = s
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in if self?.note == s { self?.note = "" } }
    }

    private static func width(_ it: Item) -> CGFloat {
        ceil((it.text as NSString).size(withAttributes: [.font: it.font]).width) + (it.icon == nil ? 0 : 16)
    }

    /// Texts of the right-side items that fit next to `left` points of diagnostics, dropping the least useful first.
    private func fitted(_ all: [Item], left: CGFloat) -> [Item] {
        var shown = all
        let room = bounds.width - left - 2 * Style.s12
        while shown.reduce(0, { $0 + Self.width($1) + Style.s16 }) > room, let worst = shown.indices.filter({ shown[$0].drop > 0 }).max(by: { shown[$0].drop < shown[$1].drop }) {
            shown.remove(at: worst)
        }
        return shown
    }

    func visibleTexts() -> [String] { fitted(items(pal), left: leftWidth()).map(\.text) }

    private func branchWidth() -> CGFloat {
        branch.isEmpty ? 0 : 16 + min(ceil((branch as NSString).size(withAttributes: [.font: Style.uiSmall]).width), 200) + Style.s16
    }

    private func leftWidth() -> CGFloat {
        [info.errors, info.warnings].reduce(Style.s12 + branchWidth()) { $0 + 18 + ceil(("\($1)" as NSString).size(withAttributes: [.font: Style.uiSmall]).width) + Style.s12 }
    }

    override func draw(_ dirty: NSRect) {
        let p = pal, f = Style.uiSmall, mid = bounds.midY
        p.bar.setFill(); bounds.fill()
        line(0, 0, bounds.width, p.border)
        var x = Style.s12
        if !branch.isEmpty {
            Style.symbol("arrow.triangle.branch", 11, p.muted)?.draw(in: NSRect(x: x, y: mid - 7, width: 14, height: 14))
            Style.text(branch, x: x + 16, midY: mid, font: f, color: p.text, maxW: 200)
            x += branchWidth()
        }
        for (sym, n, c) in [("xmark.circle", info.errors, p.error), ("exclamationmark.triangle", info.warnings, p.warn)] {
            Style.symbol(sym, 11, c)?.draw(in: NSRect(x: x, y: mid - 7, width: 14, height: 14)); x += 18
            x += Style.text("\(n)", x: x, midY: mid, font: f, color: p.text) + Style.s12
        }
        if !note.isEmpty {
            let nw = ceil((note as NSString).size(withAttributes: [.font: f]).width)
            Style.text(note, x: ((bounds.width - nw) / 2).rounded(), midY: mid, font: f, color: p.text)
        }
        var r = bounds.width - Style.s12
        trustRect = .zero
        clickRects = []
        for it in fitted(items(p), left: x).reversed() {
            let w = Style.text(it.text, x: r, midY: mid, font: it.font, color: it.color, right: true)
            if let icon = it.icon { icon.draw(in: NSRect(x: r - w - 15, y: mid - 6, width: 12, height: 12)) }
            let full = w + (it.icon == nil ? 0 : 16)
            if let c = it.click { clickRects.append((NSRect(x: r - full - 6, y: 0, width: full + 12, height: bounds.height), c)) }
            if it.trust { trustRect = NSRect(x: r - full - 6, y: 0, width: full + 12, height: bounds.height) }
            r -= full + Style.s16
        }
    }

    override func resetCursorRects() {
        for r in [trustRect] + clickRects.map(\.0) where !r.isEmpty { addCursorRect(r, cursor: .pointingHand) }
    }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if trustRect.contains(p) { onTrust() }
        else if let (r, c) = clickRects.first(where: { $0.0.contains(p) }) { if let m = onClick(c) { m.popUp(positioning: nil, at: NSPoint(x: r.minX, y: 0), in: self) } }
        else { super.mouseDown(with: e) }
    }
}
