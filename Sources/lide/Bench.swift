import AppKit

/// Headless benches, no window is shown:
///   lide --bench-open <file> [--png out.png]   first screen, full load, longest main-thread stall
///   lide --bench-edit <file>                   ~500 keystrokes spread through the file
/// Pings the main queue every ms from a thread; the slowest answer is the longest main-thread stall.
final class StallMeter {
    private let lock = NSLock()
    private var running = true, worst = 0.0, resetAt = 0.0

    var max: Double { lock.lock(); defer { lock.unlock() }; return worst }

    init() {
        Thread.detachNewThread { [self] in
            while true {
                lock.lock(); let go = running; lock.unlock()
                if !go { return }
                let sent = Bench.now()
                DispatchQueue.main.async { [self] in
                    lock.lock(); defer { lock.unlock() }
                    let l = Bench.now() - sent
                    if sent >= resetAt, l > worst { worst = l } // a ping queued before reset() measured the work before it
                }
                usleep(1000)
            }
        }
    }

    func reset() { lock.lock(); worst = 0; resetAt = Bench.now(); lock.unlock() }

    func stop() { lock.lock(); running = false; lock.unlock() }
}

enum Bench {
    static var active = false // EditorArea.open skips LSP and git work

    static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

    static func setup() -> (EditorArea, NSWindow) {
        active = true
        NSApplication.shared.setActivationPolicy(.prohibited)
        let editor = EditorArea()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = editor.view
        w.contentView?.layoutSubtreeIfNeeded()
        return (editor, w)
    }

    /// Real layout and draw of what is on screen, so timings include them. Returns the bitmap.
    @discardableResult
    static func frame(_ d: Doc, _ w: NSWindow) -> NSBitmapImageRep {
        w.contentView?.layoutSubtreeIfNeeded()
        let tv = d.textView
        tv.layoutManager!.ensureLayout(forBoundingRect: tv.visibleRect, in: tv.textContainer!)
        let v = d.scroll
        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: rep)
        return rep
    }

    static func spin(until done: () -> Bool, for secs: Double = .infinity) {
        let end = Date(timeIntervalSinceNow: secs)
        while !done() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002)) }
    }

    static func open(_ path: String, png: String?) -> Never {
        let (editor, w) = setup()
        // warm up fonts, layout and drawing on a tiny file, so the numbers below are the cost of the file itself
        let tiny = NSTemporaryDirectory() + "lide-bench-warmup.go"
        try? "package x\n\nfunc f() {}\n".write(toFile: tiny, atomically: true, encoding: .utf8)
        var warm = 0.0
        DispatchQueue.main.async { let t = now(); editor.open(URL(fileURLWithPath: tiny)); frame(editor.current!, w); warm = now() - t }
        spin { warm > 0 }
        let stall = StallMeter()
        var firstStall = 0.0
        var first = 0.0, loaded = 0.0, doc: Doc?, shot: NSBitmapImageRep?
        let t0 = now()
        DispatchQueue.main.async {
            editor.open(URL(fileURLWithPath: path))
            doc = editor.current
            shot = frame(doc!, w)
            first = now() - t0
            firstStall = first
        }
        spin { doc != nil && first > 0 }
        spin(until: { doc!.painted.length > 0 || !doc!.hasGrammar }, for: 5)
        let colors = now() - t0 // first colors for a language with a grammar
        spin(until: { false }, for: 0.03) // the ping queued behind the first chunk lands here, not in the slices below
        stall.reset()
        spin(until: { doc!.loaded }, for: 0.2) // AppKit settles the first screen in here (layout, gutter), once per open
        let settle = stall.max
        stall.reset()
        spin { doc!.loaded }
        loaded = now() - t0
        stall.stop()
        spin(until: { doc!.syntax.ts != nil || !doc!.hasGrammar }, for: 20)
        spin(until: { false }, for: 0.3) // let the paint land
        shot = frame(doc!, w)
        if let png, let data = shot?.representation(using: .png, properties: [:]) { try? data.write(to: URL(fileURLWithPath: png)) }
        frame(doc!, w)
        print(String(format: "warmup ms: %.0f", warm))
        print(String(format: "first-chunk ms: %.0f", first))
        print(String(format: "load-done ms: %.0f", loaded))
        if doc!.hasGrammar { print(String(format: "ts first colors ms: %.0f", colors)) }
        print(String(format: "first-chunk block ms: %.0f", firstStall))
        print(String(format: "first-screen settle stall ms: %.0f", settle))
        print(String(format: "max stall while streaming ms: %.0f", stall.max))
        print("line starts match a full rescan: \(doc!.starts == lineStarts(doc!.textView.string))")
        print("chars: \(doc!.textView.textStorage!.length)")
        exit(0)
    }

    static func edit(_ path: String) -> Never {
        let (editor, w) = setup()
        editor.open(URL(fileURLWithPath: path))
        let d = editor.current!
        spin { d.loaded }
        spin(until: { d.syntax.ts != nil || !d.hasGrammar }, for: 20) // tree-sitter's first parse
        d.editHook = { _, _, _ in } // the LSP feed: substring of the edit is built, as it would be for a client
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)) // first paint
        let tv = d.textView, ts = tv.textStorage!
        w.makeFirstResponder(tv)
        frame(d, w)
        var times: [Double] = []
        let spots = 250
        for i in 0..<spots {
            let loc = min(ts.length, (ts.length / spots) * i + 7)
            tv.setSelectedRange(NSRange(location: loc, length: 0))
            tv.scrollRangeToVisible(NSRange(location: loc, length: 0))
            frame(d, w) // warm: layout of this spot is not what we time
            for step in 0..<2 {
                let t = now()
                if step == 0 { tv.insertText("x", replacementRange: tv.selectedRange()) } else { tv.deleteBackward(nil) }
                if let p = d.pending { p.perform(); p.cancel() } // the debounced work (paint, LSP, diff) runs now
                frame(d, w)
                times.append(now() - t)
            }
        }
        times.sort()
        print(String(format: "p50 ms: %.2f", times[times.count / 2]))
        print(String(format: "p95 ms: %.2f", times[times.count * 95 / 100]))
        print(String(format: "max ms: %.2f", times.last!))
        print("samples: \(times.count) chars: \(ts.length)")
        exit(0)
    }
}
