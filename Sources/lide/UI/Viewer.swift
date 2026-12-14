import AppKit
import PDFKit
import UniformTypeIdentifiers

/// Images and PDFs open in a tab as a picture, not as text. Read-only: lide never writes them.
enum Viewer {
    /// The view for an image or PDF file; nil for anything else. SVG opens as text: it is text.
    static func make(_ url: URL) -> NSView? {
        guard let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        if t.conforms(to: .pdf) {
            guard let doc = PDFDocument(url: url) else { return nil }
            let v = PDFView()
            v.document = doc
            v.autoScales = true
            v.backgroundColor = Theme.background
            return v
        }
        guard t.conforms(to: .image), !t.conforms(to: .svg), let img = NSImage(contentsOf: url), img.isValid else { return nil }
        let iv = NSImageView()
        iv.image = img
        iv.imageScaling = .scaleProportionallyDown // small images at their size, big ones fit; pinch to zoom
        iv.imageAlignment = .alignCenter
        iv.animates = true // GIFs play
        iv.autoresizingMask = [.width, .height]
        let s = NSScrollView()
        s.documentView = iv
        s.allowsMagnification = true
        s.minMagnification = 0.1
        s.maxMagnification = 16
        s.hasVerticalScroller = true
        s.hasHorizontalScroller = true
        s.autohidesScrollers = true
        s.backgroundColor = Theme.background
        return s
    }

    /// Status bar language item: "PNG 1024×1024" or "PDF 3 pages".
    static func info(_ v: NSView, _ url: URL) -> String {
        let ext = url.pathExtension.uppercased()
        if let p = v as? PDFView { let n = p.document?.pageCount ?? 0; return "PDF \(n) page" + (n == 1 ? "" : "s") }
        if let img = ((v as? NSScrollView)?.documentView as? NSImageView)?.image, let rep = img.representations.first {
            return "\(ext) \(rep.pixelsWide)×\(rep.pixelsHigh)"
        }
        return ext
    }
}

func viewerSelfTest() {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-viewer-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let img = NSImage(size: NSSize(width: 3, height: 2), flipped: false) { r in NSColor.red.setFill(); r.fill(); return true }
    let png = dir.appendingPathComponent("a.png"), pdf = dir.appendingPathComponent("b.pdf"), svg = dir.appendingPathComponent("c.svg")
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    try? rep.representation(using: .png, properties: [:])!.write(to: png)
    let d = PDFDocument(); d.insert(PDFPage(image: img)!, at: 0); d.write(to: pdf)
    try? "<svg xmlns=\"http://www.w3.org/2000/svg\"/>\n".write(to: svg, atomically: true, encoding: .utf8)
    let area = EditorArea()
    let a = area.open(png)!, b = area.open(pdf)!, c = area.open(svg)!
    precondition(a.viewer is NSScrollView && a.readOnlyReason != nil, "png opens as a picture, read-only")
    precondition(Viewer.info(a.viewer!, png) == "PNG 3×2", "png info: \(Viewer.info(a.viewer!, png))")
    precondition(b.viewer is PDFView && Viewer.info(b.viewer!, pdf) == "PDF 1 page", "pdf opens in PDFKit")
    precondition(c.viewer == nil && c.readOnlyReason == nil && c.ns.hasPrefix("<svg"), "svg stays editable text")
    area.show(a)
    precondition(area.host.subviews == [a.viewer!], "the tab shows the picture, not the text view")
    precondition(area.statusInfo().lang == "PNG 3×2", "status: \(area.statusInfo().lang)")
    area.show(c)
    precondition(area.host.subviews == [c.scroll], "back to text")
}
