import AppKit

/// lide --render [--restricted] <dir> <project> [file] (flags anywhere): build the real window offscreen (never shown, no Dock icon, no activation),
/// write main-dark/main-light/palette-dark/commands-dark.png (+ diag/hover/completion when a language server answers) into dir, then exit.
func renderMain(args: [String]) -> Never {
    let usage = "usage: lide --render [--restricted] <dir> <project> [file]"
    var pos: [String] = []
    for a in args.dropFirst() where a != "--render" && a != "--restricted" {
        if a.hasPrefix("--") { FileHandle.standardError.write("unknown option \(a)\n\(usage)\n".data(using: .utf8)!); exit(2) }
        pos.append(a)
    }
    guard pos.count == 2 || pos.count == 3 else { FileHandle.standardError.write((usage + "\n").data(using: .utf8)!); exit(2) }
    let (dir, project, file) = (pos[0], pos[1], pos.count == 3 ? pos[2] : nil)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let d = AppDelegate()
    NSApp.delegate = d
    d.headless = true
    NSApp.mainMenu = d.buildMenu()
    d.buildWindow()
    let root = URL(fileURLWithPath: project).standardizedFileURL
    LSPHub.shared.resolvePath()
    d.openRoot(root)
    let restricted = args.contains("--restricted") // render a project nobody trusted: only restricted-dark.png
    if !restricted { LSPHub.trustForThisRun(root) } // a flag the user typed: trusted until exit, not saved
    d.git.refresh()
    if let file { d.editor.open(file.hasPrefix("/") ? URL(fileURLWithPath: file) : root.appendingPathComponent(file)) }
    d.window.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
    func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    func wait(_ secs: Double, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(secs)
        while !cond() { if Date() > end { return false }; spin(0.02) }
        return true
    }
    func nudge() { // an unshown window never scrolls: ask for colors once (the text already starts right of the gutter)
        guard let doc = d.editor.current else { return }
        doc.scroll.reflectScrolledClipView(doc.scroll.contentView)
    }
    func shot(_ name: String, dark: Bool) {
        d.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        nudge()
        spin(0.5)
        guard let v = d.window.contentView?.superview else { return }
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name))
        print("wrote", dir + "/" + name)
    }
    spin(2) // tree listing, git, file open, highlight
    nudge()
    if restricted {
        if let doc = d.editor.current, case .restricted? = LSPHub.shared.status(for: doc) { d.rootView.status.info.lsp = StatusBar.restricted }
        shot("restricted-dark.png", dark: true)
        exit(0)
    }
    let canDiag = d.editor.current.flatMap { LSPHub.shared.status(for: $0) } != nil // no server for this file type or untrusted: nothing to wait for
    let gotDiag = canDiag && wait(30) { d.rootView.status.info.errors > 0 } // a language server may answer; no server just means no squiggle shots
    spin(0.5)
    shot("main-dark.png", dark: true)
    shot("main-light.png", dark: false)
    d.showFilePalette(query: "ed")
    spin(0.8)
    shot("palette-dark.png", dark: true)
    d.showCommandPalette()
    spin(0.3)
    shot("commands-dark.png", dark: true)
    d.palettes.panel.reset(query: "Editor") // the Editor section with its key hints
    spin(0.2)
    shot("commands-editor-dark.png", dark: true)
    d.palettes.hide()
    if gotDiag, let doc = d.editor.current {
        let ns = doc.ns
        func at(_ s: String, _ extra: Int = 0) -> Int? {
            let r = ns.range(of: s)
            if r.location == NSNotFound { print("skipped: \"\(s)\" not found in \(doc.url.lastPathComponent)"); return nil }
            return r.location + extra
        }
        if let i = at("= total", 3) { // on the error: message under the squiggle
            d.editor.showHover(at: i)
            _ = wait(10) { d.editor.ui.hover != nil }
            shot("diag-dark.png", dark: true)
            d.editor.closeHover()
        }
        if let i = at("add(1, 2)", 1) {
            d.editor.showHover(at: i)
            _ = wait(10) { d.editor.ui.hover != nil }
            shot("hover-dark.png", dark: true)
            d.editor.closeHover()
        }
        if let i = at("fmt.Pri", 7) {
            doc.textView.setSelectedRange(NSRange(location: i, length: 0))
            d.editor.triggerCompletion()
            _ = wait(10) { d.editor.ui.list != nil }
            shot("completion-dark.png", dark: true)
            d.editor.closeCompletion()
        }
    } else {
        var why = "no open file"
        if let doc = d.editor.current {
            switch LSPHub.shared.status(for: doc) {
            case .restricted?: why = "folder not trusted"
            case .server(.ready)?: why = "the language server ran but reported no errors in this file"
            case .server(let s)?: why = "language server not ready (\(s))"
            case nil: why = "no language server for this file type"
            }
        }
        print("skipped diag/hover/completion shots: \(why)")
    }
    exit(0)
}

extension AppDelegate {
    /// lide --live-shot <dir> <project> [file]: the real app on screen; saves its own window (no Screen Recording permission
    /// needed for own windows) as live-main.png, live-palette.png, live-commands.png, then exits 0 (3 if a picture is blank,
    /// 4 if the 9 s watchdog fires, 2 for bad arguments).
    func liveShot(_ a: [String]) {
        guard a.count == 2 || a.count == 3 else { FileHandle.standardError.write("usage: lide --live-shot <dir> <project> [file]\n".data(using: .utf8)!); exit(2) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 9) { _exit(4) } // never linger
        let dir = a[0], root = URL(fileURLWithPath: a[1]).standardizedFileURL
        if a.count == 3 { editor.open(a[2].hasPrefix("/") ? URL(fileURLWithPath: a[2]) : root.appendingPathComponent(a[2])) }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var ok = true
        func capture(_ name: String) {
            guard let img = Self.windowImage(CGWindowID(self.window.windowNumber)) else {
                print("\(name): no image"); ok = false; return
            }
            let lit = Self.litFraction(img)
            print("\(name): \(img.width)x\(img.height), \(String(format: "%.1f", lit * 100))% non-black")
            if lit < 0.01 { ok = false }
            let rep = NSBitmapImageRep(cgImage: img)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name))
            print("wrote", dir + "/" + name)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            capture("live-main.png")
            self.showFilePalette(query: "ed")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                capture("live-palette.png")
                self.showCommandPalette()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    capture("live-commands.png")
                    exit(ok ? 0 : 3)
                }
            }
        }
    }

    /// Our own window as an image. CGWindowListCreateImage is deprecated (ScreenCaptureKit needs a permission prompt), so look it up at run time.
    static func windowImage(_ id: CGWindowID) -> CGImage? {
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil } // RTLD_DEFAULT
        let f = unsafeBitCast(sym, to: Fn.self)
        return f(.null, CGWindowListOption.optionIncludingWindow.rawValue, id, CGWindowImageOption.boundsIgnoreFraming.rawValue)?.takeRetainedValue()
    }

    /// Share of pixels that are not (nearly) black.
    static func litFraction(_ img: CGImage) -> Double {
        let w = img.width, h = img.height
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var lit = 0
        for i in 0..<(w * h) where p[i * 4 + 3] > 0 && (Int(p[i * 4]) + Int(p[i * 4 + 1]) + Int(p[i * 4 + 2])) > 24 { lit += 1 }
        return Double(lit) / Double(w * h)
    }
}
