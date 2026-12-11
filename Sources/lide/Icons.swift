import AppKit
import CoreText

enum IconTheme: String, CaseIterable {
    case material = "Material", seti = "Seti", finder = "Finder"
}

/// File icons for the tree. Material (multi-color SVGs) and Seti (one icon font) are embedded in
/// IconData.swift; Finder asks macOS.
enum Icons {
    static var theme: IconTheme {
        get { IconTheme(rawValue: UserDefaults.standard.string(forKey: "iconTheme") ?? "") ?? .material }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "iconTheme"); cache.removeAll() }
    }

    private static var cache: [String: NSImage] = [:]
    private static let size = NSSize(width: 16, height: 16)

    private static let setiFont: NSFont? = {
        guard let data = Data(base64Encoded: IconData.setiWoffBase64),
              let desc = (CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor])?.first
        else { return nil }
        return CTFontCreateWithFontDescriptor(desc, 18, nil) as NSFont
    }()

    static func icon(for url: URL, isDir: Bool, expanded: Bool) -> NSImage {
        if theme == .finder {
            let i = NSWorkspace.shared.icon(forFile: url.path)
            i.size = size
            return i
        }
        let name = url.lastPathComponent.lowercased(), ext = url.pathExtension.lowercased()
        let key = theme.rawValue + (isDir ? (expanded ? "|dir-open" : "|dir") : "|" + name)
        if let i = cache[key] { return i }
        let img = theme == .material ? material(name, ext, isDir, expanded) : seti(name, ext, isDir, expanded)
        img.size = size
        cache[key] = img
        return img
    }

    private static func material(_ name: String, _ ext: String, _ isDir: Bool, _ expanded: Bool) -> NSImage {
        let icon = isDir ? (expanded ? IconData.materialFolderOpen : IconData.materialFolder)
            : IconData.matKeys["name:" + name] ?? IconData.matKeys["ext:" + ext] ?? IconData.materialFile
        return IconData.svg[icon].flatMap { NSImage(data: Data($0.utf8)) } ?? NSImage()
    }

    private static func seti(_ name: String, _ ext: String, _ isDir: Bool, _ expanded: Bool) -> NSImage {
        if isDir { // Seti has no folder icons
            return NSImage(systemSymbolName: expanded ? "folder" : "folder.fill", accessibilityDescription: nil) ?? NSImage()
        }
        guard let font = setiFont,
              let (glyph, rgb) = IconData.setiKeys["name:" + name] ?? IconData.setiKeys["ext:" + ext] ?? IconData.setiKeys["file"],
              let scalar = UnicodeScalar(glyph) else { return NSImage() }
        let str = NSAttributedString(string: String(scalar), attributes: [.font: font, .foregroundColor: Theme.hex(rgb)])
        return NSImage(size: size, flipped: false) { rect in
            let s = str.size()
            str.draw(at: NSPoint(x: (rect.width - s.width) / 2, y: (rect.height - s.height) / 2))
            return true
        }
    }
}
