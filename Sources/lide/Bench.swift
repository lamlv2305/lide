import AppKit
import TreeSitter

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
        d.map?.displayIfNeeded() // minimap: timed too, only what changed is drawn, as on screen
        let v = d.scroll
        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        d.map?.isHidden = true // it sits in the scroll view: drawn once above, not again in this capture
        v.cacheDisplay(in: v.bounds, to: rep)
        d.map?.isHidden = false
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
        spin(until: { doc!.painted.length > 0 || doc!.lang == nil }, for: 5)
        let colors = now() - t0 // first colors (grammar or regex)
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
        if doc!.lang != nil { print(String(format: "first colors ms: %.0f", colors)) }
        print(String(format: "first-chunk block ms: %.0f", firstStall))
        print(String(format: "first-screen settle stall ms: %.0f", settle))
        print(String(format: "max stall while streaming ms: %.0f", stall.max))
        print("line starts match a full rescan: \(doc!.starts == lineStarts(doc!.textView.string))")
        print("chars: \(doc!.textView.textStorage!.length)")
        exit(0)
    }

    /// Enter at the end of 250 lines spread through the file: the key, the recolor and the frame, timed per press.
    static func enter(_ path: String) -> Never {
        let (editor, w) = setup()
        editor.open(URL(fileURLWithPath: path))
        let d = editor.current!
        spin { d.loaded }
        spin(until: { d.syntax.ts != nil || !d.hasGrammar }, for: 20)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        let tv = d.textView, ts = tv.textStorage!
        w.makeFirstResponder(tv)
        var times: [Double] = []
        for i in 0..<250 {
            let ns = d.ns
            let end = NSMaxRange(ns.lineRange(for: NSRange(location: min(ns.length - 1, (ns.length / 250) * i), length: 0))) - 1
            tv.setSelectedRange(NSRange(location: end, length: 0))
            tv.scrollRangeToVisible(NSRange(location: end, length: 0))
            frame(d, w)
            let before = ts.length, t = now()
            _ = editor.textView(tv, doCommandBy: #selector(NSResponder.insertNewline(_:)))
            if let p = d.pending { p.perform(); p.cancel() }
            frame(d, w)
            times.append(now() - t)
            tv.insertText("", replacementRange: NSRange(location: end, length: ts.length - before)) // put the text back, not timed
            if let p = d.pending { p.perform(); p.cancel() }
        }
        times.sort()
        print(String(format: "enter p50 ms: %.2f", times[times.count / 2]))
        print(String(format: "enter p95 ms: %.2f", times[times.count * 95 / 100]))
        exit(0)
    }

    /// Gutter diff: the hand-written myersMatches vs the stdlib difference(from:), same inputs, same marks.
    static func diff() -> Never {
        func stdMatches(_ a: [Int], _ b: [Int]) -> [(Int, Int)] {
            let d = b.difference(from: a)
            var del = IndexSet(), ins = IndexSet()
            for c in d { switch c { case .remove(let o, _, _): del.insert(o); case .insert(let o, _, _): ins.insert(o) } }
            let ka = (0..<a.count).filter { !del.contains($0) }, kb = (0..<b.count).filter { !ins.contains($0) }
            return Array(zip(ka, kb))
        }
        var rng = SystemRandomNumberGenerator()
        let base = (0..<10_000).map { _ in Int.random(in: 0..<Int.max, using: &rng) }
        func edited(_ n: Int) -> [Int] {
            var b = base
            for _ in 0..<n { let i = Int.random(in: 0..<b.count, using: &rng); if Bool.random(using: &rng) { b[i] = -i } else { b.insert(-i - 1, at: i) } }
            return b
        }
        let cases: [(String, [Int])] = [("1 edit", edited(1)), ("50 edits", edited(50)), ("400 edits", edited(400)),
                                         ("all different", (0..<10_000).map { -$0 - 1 })]
        for (name, b) in cases {
            var t1: [Double] = [], t2: [Double] = []
            var m1: [(Int, Int)]? = nil, m2: [(Int, Int)] = []
            for _ in 0..<7 {
                var t = now(); m1 = myersMatches(base, b, maxD: 1000); t1.append(now() - t)
                t = now(); m2 = stdMatches(base, b); t2.append(now() - t)
            }
            let same = m1.map { $0.count == m2.count } ?? false
            print(String(format: "%@: hand-written %.2f ms (%@), stdlib %.2f ms, same match count: %@", name, t1.sorted()[3], m1 == nil ? "gave up: >1000 edits" : "ok", t2.sorted()[3], same ? "yes" : "no"))
        }
        exit(0)
    }

    /// LSP message decode: JSONSerialization vs yyjson (FastJSON), bytes to what the client reads, plus the decode step after it.
    static func json(_ paths: [String]) -> Never {
        func use(_ m: [String: Any]?) -> Int { // what LSPClientDocs / LSPDecode do with each reply
            let r = m?["result"]
            if let d = (r as? [String: Any])?["data"] as? [Int] { return d.count }
            if (r as? [String: Any])?["items"] != nil { return LSPDecode.completion(r).items.count }
            return LSPDecode.hover(r)?.count ?? 0
        }
        for p in paths {
            let data = try! Data(contentsOf: URL(fileURLWithPath: p))
            var t1: [Double] = [], t2: [Double] = [], same = true
            for _ in 0..<9 {
                autoreleasepool {
                    var t = now(); let a = try? JSONSerialization.jsonObject(with: data) as? [String: Any]; let ua = use(a); t1.append(now() - t)
                    t = now(); let b = FastJSON.parse(data) as? [String: Any]; let ub = use(b); t2.append(now() - t)
                    same = same && ua == ub && ua > 0 && (a.map { NSDictionary(dictionary: $0) } == b.map { NSDictionary(dictionary: $0) })
                }
            }
            print(String(format: "%@ (%d KB): JSONSerialization %.3f ms, yyjson %.3f ms, same values: %@", (p as NSString).lastPathComponent, data.count / 1024, t1.sorted()[4], t2.sorted()[4], same ? "yes" : "NO"))
        }
        exit(0)
    }

    /// Fresh tree-sitter parse of a whole file: median of 5, and how many ERROR nodes the tree has.
    static func parse(_ path: String) -> Never {
        let text = try! String(contentsOfFile: path, encoding: .utf8) as NSString
        guard let lang = LanguagePack.forExtension((path as NSString).pathExtension)?.ts else { print("no grammar"); exit(1) }
        var ms: [Double] = [], doc: TSDoc?
        for _ in 0..<5 { let t = now(); doc = TSDoc(lang, text: text); ms.append(now() - t) }
        func errors(_ n: TSNode) -> Int {
            (0..<ts_node_child_count(n)).reduce(ts_node_is_error(n) || ts_node_is_missing(n) ? 1 : 0) { $0 + errors(ts_node_child(n, $1)) }
        }
        let root = ts_tree_root_node(doc!.treeRef!)
        print(String(format: "first parse ms (query compile included): %.1f", ms[0]))
        print(String(format: "fresh parse ms: %.1f", ms.sorted()[2]))
        print("has error: \(ts_node_has_error(root)) error nodes: \(errors(root))")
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
        var times: [Double] = [], busy: [Double] = []
        let spots = 250
        for i in 0..<spots {
            let loc = min(ts.length, (ts.length / spots) * i + 7)
            tv.setSelectedRange(NSRange(location: loc, length: 0))
            tv.scrollRangeToVisible(NSRange(location: loc, length: 0))
            frame(d, w) // warm: layout of this spot is not what we time
            for step in 0..<2 {
                let t = now()
                if step == 0 { tv.insertText("x", replacementRange: tv.selectedRange()) } else { tv.deleteBackward(nil) }
                if let p = d.pending { if !d.hasGrammar { d.painted = NSRange(location: 0, length: 0) }; p.perform(); p.cancel() } // the debounced work (paint, LSP, diff) runs now
                frame(d, w)
                busy.append(now() - t) // main thread held: typing waits on this
                if d.lang != nil && !d.hasGrammar && d.painted.length == 0 { spin(until: { d.painted.length > 0 }, for: 2); frame(d, w) } // a big regex paint lands async: wait for the colors
                times.append(now() - t)
            }
        }
        times.sort()
        busy.sort()
        print(String(format: "main p50 ms: %.2f", busy[busy.count / 2]))
        print(String(format: "main p95 ms: %.2f", busy[busy.count * 95 / 100]))
        print(String(format: "p50 ms: %.2f", times[times.count / 2]))
        print(String(format: "p95 ms: %.2f", times[times.count * 95 / 100]))
        print(String(format: "max ms: %.2f", times.last!))
        print("samples: \(times.count) chars: \(ts.length)")
        exit(0)
    }
}
