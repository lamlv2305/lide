import AppKit

// Zed One Dark / One Light tokens, fonts and spacing. Views read colors via `pal` (follows effectiveAppearance).
struct Pal {
    let name: String
    let dark: Bool
    let bg, panel, bar, border, borderVariant, focus: NSColor
    let text, fg, muted, placeholder, accent: NSColor
    let selection, currentLine, lineNo, lineNoActive, selectedRow, hover, searchMatch: NSColor
    let error, warn, info, hint, gitAdd, gitMod, gitDel: NSColor
    let syntax: [String: NSColor]

    func color(for capture: String) -> NSColor {
        var k = Substring(capture)
        while true {
            if let c = syntax[String(k)] { return c }
            guard let i = k.lastIndex(of: ".") else { return fg }
            k = k[..<i]
        }
    }
}

func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a)
}

enum Style {
    static let oneDark = Pal(
        name: "One Dark", dark: true, bg: hex(0x282c33), panel: hex(0x2f343e), bar: hex(0x3b414d), border: hex(0x464b57),
        borderVariant: hex(0x363c46), focus: hex(0x47679e),
        text: hex(0xdce0e5), fg: hex(0xacb2be), muted: hex(0xa9afbc), placeholder: hex(0x878a98), accent: hex(0x74ade8),
        selection: hex(0x74ade8, 0x3d / 255), currentLine: hex(0x2f343e, 0xbf / 255), lineNo: hex(0x4e5a5f), lineNoActive: hex(0xd0d4da),
        selectedRow: hex(0x454a56), hover: hex(0x363c46), searchMatch: hex(0x74ade8, 0x66 / 255),
        error: hex(0xd07277), warn: hex(0xdec184), info: hex(0x74ade8), hint: hex(0x788ca6),
        gitAdd: hex(0xa1c181), gitMod: hex(0xdec184), gitDel: hex(0xd07277),
        syntax: [
            "keyword": hex(0xb477cf), "string": hex(0xa1c181), "string.escape": hex(0x878e98), "string.special": hex(0xbf956a),
            "function": hex(0x73ade9), "function.method": hex(0x73ade9), "type": hex(0x6eb4bf), "comment": hex(0x5d636f),
            "number": hex(0xbf956a), "boolean": hex(0xbf956a), "constant": hex(0xdfc184), "variable": hex(0xacb2be),
            "variable.parameter": hex(0xacb2be), "property": hex(0xd07277), "operator": hex(0x6eb4bf),
            "punctuation": hex(0xacb2be), "punctuation.bracket": hex(0xb2b9c6), "tag": hex(0x74ade8), "attribute": hex(0x73ade9),
            "escape": hex(0x878e98), "constructor": hex(0x73ade9), "label": hex(0x74ade8), "module": hex(0xacb2be), "namespace": hex(0xacb2be),
        ])

    // ponytail: light values not in the brief (placeholder, error, warn, hover, line numbers) are picked by eye for >= 4.5:1 text.
    static let oneLight = Pal(
        name: "One Light", dark: false, bg: hex(0xfafafa), panel: hex(0xebebec), bar: hex(0xdcdcdd), border: hex(0xc9c9ca),
        borderVariant: hex(0xdfdfe0), focus: hex(0x5c78e2),
        text: hex(0x242529), fg: hex(0x383a42), muted: hex(0x58585a), placeholder: hex(0x7c7d82), accent: hex(0x4560d6),
        selection: hex(0x5c78e2, 0x3d / 255), currentLine: hex(0xebebec, 0xbf / 255), lineNo: hex(0xa0a1a7), lineNoActive: hex(0x383a42),
        selectedRow: hex(0xd0d0d2), hover: hex(0xe2e2e3), searchMatch: hex(0x5c78e2, 0x4d / 255),
        error: hex(0xb8412f), warn: hex(0x8a6400), info: hex(0x3d54c4), hint: hex(0x5a6b85),
        gitAdd: hex(0x3f7d34), gitMod: hex(0x8a6400), gitDel: hex(0xb8412f),
        syntax: [
            "keyword": hex(0xa449ab), "string": hex(0x649f57), "string.escape": hex(0x7c7d82), "string.special": hex(0xad6e25),
            "function": hex(0x5b79e3), "function.method": hex(0x5b79e3), "type": hex(0x3882b7), "comment": hex(0xa2a3a7),
            "number": hex(0xad6e25), "boolean": hex(0xad6e25), "constant": hex(0xc18401), "variable": hex(0x242529),
            "variable.parameter": hex(0x383a42), "property": hex(0xd3604f), "operator": hex(0x3882b7),
            "punctuation": hex(0x383a42), "punctuation.bracket": hex(0x4d4f52), "tag": hex(0x5b79e3), "attribute": hex(0x5b79e3),
            "escape": hex(0x7c7d82), "constructor": hex(0x5b79e3), "label": hex(0x5c78e2), "module": hex(0x383a42), "namespace": hex(0x383a42),
        ])

    /// Color that follows light/dark (also in temporary attributes and layer-free drawing).
    static func dyn(_ f: @escaping (Pal) -> NSColor) -> NSColor { NSColor(name: nil) { f(pal($0)) } }

    /// The dark and light pick from the themeDark / themeLight prefs, kept ready so pal() never reads UserDefaults.
    final class Picks {
        private let lock = NSLock()
        private var d = Style.oneDark, l = Style.oneLight
        init() {
            reload()
            // writes that skip the Themes setters (tests, defaults tool) come through here
            NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { [weak self] _ in self?.reload() }
        }
        func reload() {
            let (nd, nl) = (Themes.named(Themes.dark, dark: true), Themes.named(Themes.light, dark: false))
            lock.lock(); (d, l) = (nd, nl); lock.unlock()
        }
        func get(dark: Bool) -> Pal { lock.lock(); defer { lock.unlock() }; return dark ? d : l }
    }
    static let picks = Picks()
    /// A theme shown without being picked (the theme picker's live preview). Wins over the prefs while set.
    static var preview: Pal?

    static func pal(_ a: NSAppearance?) -> Pal {
        preview ?? picks.get(dark: a?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    }
    static var current: Pal { pal(NSApp?.effectiveAppearance) }

    static let ui = NSFont.systemFont(ofSize: 13)
    static let uiSmall = NSFont.systemFont(ofSize: 12)
    static let mono = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
    static let s4: CGFloat = 4, s6: CGFloat = 6, s8: CGFloat = 8, s12: CGFloat = 12, s16: CGFloat = 16
    static let tabH: CGFloat = 32, statusH: CGFloat = 24, findH: CGFloat = 36, rowH: CGFloat = 28

    static func luminance(_ c: NSColor) -> Double {
        let s = c.usingColorSpace(.sRGB) ?? c
        func f(_ v: CGFloat) -> Double { let d = Double(v); return d <= 0.03928 ? d / 12.92 : pow((d + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(s.redComponent) + 0.7152 * f(s.greenComponent) + 0.0722 * f(s.blueComponent)
    }
    static func contrast(_ a: NSColor, _ b: NSColor) -> Double {
        let (x, y) = (luminance(a), luminance(b)); return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    // UI text must reach 4.5:1 on the surfaces it sits on. Returns failures (empty = ok).
    // A theme whose published body color is below 4.5:1 (Themes.bodyExempt) is not held to fg/bg.
    static func contrastFailures(_ pals: [Pal] = Themes.builtin) -> [String] {
        var out: [String] = []
        for p in pals {
            let n = p.name
            let pairs: [(String, NSColor, NSColor)] = [
                ("text/bg", p.text, p.bg), ("text/panel", p.text, p.panel), ("text/bar", p.text, p.bar), ("text/selectedRow", p.text, p.selectedRow),
                ("fg/bg", p.fg, p.bg), ("muted/bg", p.muted, p.bg), ("muted/panel", p.muted, p.panel), ("muted/bar", p.muted, p.bar),
                ("accent/bg", p.accent, p.bg), ("accent/panel", p.accent, p.panel),
            ]
            // status icons are not text: 3:1 is enough
            let icons: [(String, NSColor, NSColor)] = [("error/bar", p.error, p.bar), ("warn/bar", p.warn, p.bar)]
            for (k, a, b) in pairs where contrast(a, b) < 4.5 && !(k == "fg/bg" && Themes.bodyExempt.contains(n)) { out.append("\(n) \(k) \(String(format: "%.2f", contrast(a, b)))") }
            for (k, a, b) in icons where contrast(a, b) < 3 { out.append("\(n) \(k) \(String(format: "%.2f", contrast(a, b)))") }
        }
        return out
    }

    static func symbol(_ name: String, _ size: CGFloat, _ color: NSColor, weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [color])))
    }

    // Draws one line of text vertically centered on midY, truncated to maxW. Returns the width used.
    @discardableResult
    static func text(_ s: String, x: CGFloat, midY: CGFloat, font: NSFont, color: NSColor, maxW: CGFloat = .greatestFiniteMagnitude, right: Bool = false) -> CGFloat {
        let ps = NSMutableParagraphStyle(); ps.lineBreakMode = .byTruncatingTail
        let at: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: ps]
        let sz = (s as NSString).size(withAttributes: at)
        let w = min(ceil(sz.width), maxW)
        let ox = right ? x - w : x
        (s as NSString).draw(with: NSRect(x: ox, y: midY - sz.height / 2, width: w, height: ceil(sz.height)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: at)
        return w
    }
}

// Base for the custom-drawn views: flipped, redraws when the appearance flips.
class StyledView: NSView {
    var pal: Pal { Style.pal(effectiveAppearance) }
    override var isFlipped: Bool { true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle(); needsDisplay = true }
    func restyle() {}
    func line(_ y: CGFloat, _ x0: CGFloat, _ x1: CGFloat, _ c: NSColor) { c.setFill(); NSRect(x: x0, y: y, width: x1 - x0, height: 1).fill() }
}
