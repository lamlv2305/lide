import AppKit

/// lide --render <dir> <project> [file]: build the real window offscreen (never shown, no Dock icon, no activation),
/// write main-dark.png, main-light.png, palette-dark.png, palette-light.png and commands-dark.png into dir, then exit.
func renderMain(dir: String, project: String, file: String?) -> Never {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let d = AppDelegate()
    NSApp.delegate = d
    d.headless = true
    NSApp.mainMenu = d.buildMenu()
    d.buildWindow()
    let root = URL(fileURLWithPath: project).standardizedFileURL
    d.openRoot(root)
    d.git.refresh()
    if let file { d.editor.open(file.hasPrefix("/") ? URL(fileURLWithPath: file) : root.appendingPathComponent(file)) }
    d.window.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    func shot(_ name: String, dark: Bool) {
        d.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        spin(0.4)
        guard let v = d.window.contentView?.superview else { return }
        v.layoutSubtreeIfNeeded()
        d.window.contentView?.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name))
        print("wrote", dir + "/" + name)
    }
    spin(2) // tree listing, git, file open, highlight
    if let doc = d.editor.current { // never shown, so nothing scrolled the text clear of the gutter or asked for colors: do it once
        let clip = doc.scroll.contentView
        clip.scroll(to: NSPoint(x: -clip.contentInsets.left, y: 0))
        doc.scroll.reflectScrolledClipView(clip)
        spin(0.5)
    }
    shot("main-dark.png", dark: true)
    shot("main-light.png", dark: false)
    d.showFilePalette(query: "ed")
    spin(0.8)
    shot("palette-light.png", dark: false)
    shot("palette-dark.png", dark: true)
    d.showCommandPalette()
    d.palettes.panel.reset(query: "")
    spin(0.3)
    shot("commands-dark.png", dark: true)
    exit(0)
}
