import AppKit

// Offscreen render of every standalone view in dark and light. No window is shown.
@MainActor func renderUIPreview(to dir: URL) {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func shot(_ name: String, _ w: CGFloat, _ h: CGFloat, dark: Bool, pad: CGFloat = 0, _ make: (Pal) -> NSView) {
        let app = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let p = Style.pal(app)
        let host = StyledView(frame: NSRect(x: 0, y: 0, width: w + 2 * pad, height: h + 2 * pad))
        host.appearance = app; host.wantsLayer = true
        host.layer?.backgroundColor = (pad > 0 ? p.bg : .clear).cgColor
        let v = make(p); v.frame.origin = NSPoint(x: pad, y: pad)
        if v.frame.width == 0 { v.frame.size = NSSize(width: w, height: h) }
        host.frame.size = NSSize(width: v.frame.width + 2 * pad, height: v.frame.height + 2 * pad)
        host.addSubview(v); host.layoutSubtreeIfNeeded()
        for s in [v] + v.subviews { s.layoutSubtreeIfNeeded() }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        rep.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    }
    let fileIcon = Style.symbol("doc.text", 13, Style.pal(NSAppearance(named: .darkAqua)).muted)
    for dark in [true, false] {
        shot("tabbar", 720, Style.tabH, dark: dark) { _ in
            let t = TabBar(frame: NSRect(x: 0, y: 0, width: 720, height: Style.tabH))
            t.tabs = [TabItem(title: "main.swift", icon: fileIcon), TabItem(title: "Editor.swift", dirty: true, icon: fileIcon),
                      TabItem(title: "Highlight.swift", icon: fileIcon), TabItem(title: "a_very_long_file_name_for_truncation.go", icon: fileIcon)]
            t.active = 1; return t
        }
        shot("statusbar", 720, Style.statusH, dark: dark) { _ in
            let s = StatusBar(frame: NSRect(x: 0, y: 0, width: 720, height: Style.statusH))
            s.info = StatusInfo(errors: 2, warnings: 5, line: 128, col: 17, lang: "Go", lsp: "gopls", lspLook: .ready, selected: 12,
                                indent: "Tab Size: 4", encoding: "UTF-8", eol: "LF"); return s
        }
        shot("palette", 560, 300, dark: dark, pad: 24) { _ in
            let pl = PalettePanel(frame: NSRect(x: 0, y: 0, width: 560, height: 100))
            pl.items = [
                ListRow(title: "Editor.swift", subtitle: "Sources/lide", hint: "", icon: fileIcon),
                ListRow(title: "EditorArea.open", subtitle: "Sources/lide/Editor.swift", icon: fileIcon),
                ListRow(title: "Highlight.swift", subtitle: "Sources/lide", icon: fileIcon),
                ListRow(title: "Toggle Sidebar", hint: "⌘B"), ListRow(title: "Go to Line", hint: "⌃G"),
                ListRow(title: "Format Document", hint: "⇧⌥F"), ListRow(title: "Find in Files", hint: "⇧⌘F"),
            ]
            pl.reset(query: "ed"); pl.placeholder = "Go to file…"; return pl
        }
        shot("palette-empty", 560, 120, dark: dark, pad: 24) { _ in
            let pl = PalettePanel(frame: NSRect(x: 0, y: 0, width: 560, height: 100))
            pl.items = [ListRow(title: "Toggle Sidebar")]; pl.reset(query: "zzz"); return pl
        }
        shot("findbar", 720, Style.findH, dark: dark) { _ in
            let f = FindBar(frame: NSRect(x: 0, y: 0, width: 720, height: Style.findH))
            f.set(query: "func "); f.setCount(current: 3, total: 41); f.layoutSubtreeIfNeeded()
            return f
        }
        shot("hover", 480, 120, dark: dark, pad: 24) { _ in
            let h = HoverPopover(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
            h.set("func position(of offset: Int) -> (line: Int, col: Int)\n\nReturns the zero-based line and UTF-16 column for an offset into the document text.")
            return h
        }
        shot("completion", 380, 230, dark: dark, pad: 24) { p in
            let c = CompletionList(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
            let k: [(String, String, String)] = [("appendString", "func", "(s: String)"), ("append", "func", "(contentsOf:)"), ("applyFont", "func", "()"),
                ("appearance", "var", "NSAppearance"), ("Array", "struct", ""), ("assert", "func", "(_:_:)")]
            c.set(k.map { ListRow(title: $0.0, hint: $0.2, dot: p.color(for: $0.1 == "func" ? "function" : $0.1 == "var" ? "property" : "type"), matches: [0, 1]) })
            c.move(1); return c
        }
    }
}
