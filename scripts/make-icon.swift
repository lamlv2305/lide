// Draws the lide app icon (1024x1024 PNG). Usage: swift scripts/make-icon.swift out.png
import AppKit

let S: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: S, height: S)
NSGraphicsContext.saveGraphicsState()
let nsctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = nsctx
let g = nsctx.cgContext
func c(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}

// Body: 824px squircle-ish rounded square, centered (Apple grid: 100px margin).
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let path = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

// Soft drop shadow under the body.
g.saveGState()
g.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: c(0x000000, 0.45).cgColor)
c(0x21252b).setFill(); path.fill()
g.restoreGState()

// Clip to body, draw gradient and mark.
g.saveGState()
path.addClip()
NSGradient(colors: [c(0x3a404c), c(0x23272e)])!.draw(in: body, angle: -90)
// faint top highlight
NSGradient(colors: [c(0xffffff, 0.10), c(0xffffff, 0)])!.draw(in: CGRect(x: 100, y: 640, width: 824, height: 284), angle: -90)

// Speed streaks (left of the bar).
let accent = c(0x74ade8)
func bar(_ r: CGRect, _ col: NSColor) {
    col.setFill()
    NSBezierPath(roundedRect: r, xRadius: min(r.width, r.height) / 2, yRadius: min(r.width, r.height) / 2).fill()
}
bar(CGRect(x: 232, y: 600, width: 150, height: 44), c(0xacb2be, 0.30))
bar(CGRect(x: 292, y: 490, width: 150, height: 44), c(0xacb2be, 0.45))
bar(CGRect(x: 352, y: 380, width: 150, height: 44), c(0xacb2be, 0.60))

// The "l": bold cursor bar with glow.
let l = CGRect(x: 548, y: 232, width: 120, height: 560)
g.saveGState()
g.setShadow(offset: .zero, blur: 50, color: accent.withAlphaComponent(0.75).cgColor)
bar(l, accent)
g.restoreGState()
NSGradient(colors: [c(0xa6ccf5), c(0x74ade8)])!.draw(in: NSBezierPath(roundedRect: l, xRadius: 60, yRadius: 60), angle: -90)

// Closing bracket to the right of the bar.
let br = NSBezierPath()
br.lineWidth = 56; br.lineCapStyle = .round; br.lineJoinStyle = .round
br.move(to: CGPoint(x: 740, y: 760)); br.line(to: CGPoint(x: 800, y: 760))
br.line(to: CGPoint(x: 800, y: 264)); br.line(to: CGPoint(x: 740, y: 264))
c(0xdce0e5, 0.92).setStroke(); br.stroke()
g.restoreGState()

// Inner edge.
c(0xffffff, 0.12).setStroke()
let edge = NSBezierPath(roundedRect: body.insetBy(dx: 1, dy: 1), xRadius: 184, yRadius: 184)
edge.lineWidth = 2; edge.stroke()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
