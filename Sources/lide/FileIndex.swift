import AppKit

/// Cached file list of the open folders for Cmd-P. rg --files runs off main; ranking runs off main and returns the top N.
final class FileIndex {
    static let shared = FileIndex()

    struct Entry {
        let path: String
        let lower: [UInt8] // lowercased UTF-8, for byte matching
        let nameStart: Int // offset of the file name inside lower
        init(_ path: String) {
            self.path = path
            lower = Array(path.lowercased().utf8)
            nameStart = (lower.lastIndex(of: 47) ?? -1) + 1
        }
    }

    private let lock = NSLock()
    private var cache: [String: [Entry]] = [:]
    private var token = 0
    private let queue = DispatchQueue(label: "lide.fileindex", qos: .userInitiated, attributes: .concurrent)

    /// Cached paths of these folders (empty until the first refresh ends).
    func paths(_ f: Folders) -> [String] { entries(f).map(\.path) }
    private func entries(_ f: Folders) -> [Entry] { lock.lock(); defer { lock.unlock() }; return cache[f.key] ?? [] }

    /// Re-list the folders off main; done runs on main when the cache is replaced.
    func refresh(_ f: Folders, done: @escaping () -> Void) {
        queue.async {
            let e = FileIndex.list(f)
            self.lock.lock(); self.cache[f.key] = e; self.lock.unlock()
            DispatchQueue.main.async(execute: done)
        }
    }

    /// Rank off main. done(top paths, number of matches) runs on main; if a newer search started, it is not called.
    func search(_ f: Folders, _ query: String, limit: Int = 200, done: @escaping ([String], Int) -> Void) {
        lock.lock(); token += 1; let t = token; lock.unlock()
        queue.async {
            let e = self.entries(f)
            let top = FileIndex.rank(e, query, limit: limit)
            DispatchQueue.main.async {
                self.lock.lock(); let latest = self.token == t; self.lock.unlock()
                if latest { done(top, e.count) }
            }
        }
    }

    /// rg --files, blocking. Call off main. ponytail: reads the whole output before sorting; 200k files is ~15 MB.
    static func list(_ f: Folders) -> [Entry] {
        guard let exe = Ripgrep.exe else { return [] }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = Ripgrep.fileArgs(roots: f.paths)
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var paths = data.split(separator: 10).prefix(500_000).map { f.rel(String(decoding: $0, as: UTF8.self)) }
        paths.sort()
        var prev: String?
        paths.removeAll { p in defer { prev = p }; return p == prev } // a folder inside another open folder: its files came twice
        return paths.map(Entry.init)
    }

    /// Same tiers as Ripgrep.rank: name prefix, name contains, path contains, letters in order; shorter path wins ties.
    static func rank(_ files: [Entry], _ query: String, limit: Int = 200) -> [String] {
        let q = Array(query.lowercased().utf8)
        if q.isEmpty { return files.prefix(limit).map(\.path) }
        var scored: [(score: Int, idx: Int)] = []
        for (i, f) in files.enumerated() {
            let l = f.lower
            let tier: Int
            if l.count - f.nameStart >= q.count && l[f.nameStart..<(f.nameStart + q.count)].elementsEqual(q) { tier = 0 }
            else if find(q, in: l, from: f.nameStart) { tier = 1000 }
            else if find(q, in: l, from: 0) { tier = 2000 }
            else if inOrder(q, l) { tier = 3000 }
            else { continue }
            scored.append((tier + l.count, i))
        }
        scored.sort { $0.score != $1.score ? $0.score < $1.score : $0.idx < $1.idx }
        return scored.prefix(limit).map { files[$0.idx].path }
    }

    private static func find(_ q: [UInt8], in h: [UInt8], from: Int) -> Bool {
        let n = h.count - q.count
        guard n >= from else { return false }
        let c = q[0]
        var i = from
        while i <= n {
            if h[i] == c {
                var j = 1
                while j < q.count && h[i + j] == q[j] { j += 1 }
                if j == q.count { return true }
            }
            i += 1
        }
        return false
    }

    private static func inOrder(_ q: [UInt8], _ h: [UInt8]) -> Bool {
        var j = 0
        for b in h where j < q.count && b == q[j] { j += 1 }
        return j == q.count
    }

    /// Palette rows for ranked paths: file name as title, folder muted, query letters emphasized in the name.
    static func rows(_ paths: [String], query: String) -> [ListRow] {
        let q = Array(query.lowercased()) 
        return paths.map { p in
            let ns = p as NSString
            let name = ns.lastPathComponent, dir = ns.deletingLastPathComponent
            var m: [Int] = [], j = 0
            for (i, ch) in name.lowercased().enumerated() where j < q.count && ch == q[j] { m.append(i); j += 1 }
            return ListRow(title: name, subtitle: dir, matches: j == q.count ? m : [])
        }
    }
}

// MARK: checks (t6 wires these to flags)

private func spin(_ seconds: Double, until done: () -> Bool = { false }) {
    let end = Date().addingTimeInterval(seconds)
    while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

/// Streaming parser, ranking order, cancel. Precondition crash = fail. Call from the main thread.
func searchSelfTest() {
    // lines split across chunks, and a UTF-8 character cut in the middle
    var sp = LineSplitter()
    let bytes = Array("ab\né\nlast".utf8) // é is C3 A9
    var got: [String] = []
    for piece in [bytes[0..<4], bytes[4..<5], bytes[5..<7], bytes[7...]] { got += sp.feed(Data(piece)).map { String(decoding: $0, as: UTF8.self) } }
    precondition(got == ["ab", "é"], "split: \(got)")
    precondition(sp.finish().map { String(decoding: $0, as: UTF8.self) } == ["last"], "split tail")

    // ranking
    let sample = ["src/main.go", "docs/domain.md", "main.go", "x/m_a_i_n.txt", "other.go"]
    let idx = sample.map(FileIndex.Entry.init)
    precondition(FileIndex.rank(idx, "main") == ["main.go", "src/main.go", "docs/domain.md", "x/m_a_i_n.txt"], "rank order")
    precondition(FileIndex.rank(idx, "MAIN") == FileIndex.rank(idx, "main"), "rank case")
    precondition(FileIndex.rank(idx, "", limit: 2) == ["src/main.go", "docs/domain.md"], "rank empty")
    precondition(FileIndex.rank(idx, "zzz").isEmpty, "rank none")
    var many: [String] = []
    for i in 0..<500 { many.append("dir\(i % 7)/file\(i).swift"); many.append("pkg/mod\(i)/main_\(i).go") }
    many.sort()
    for q in ["main", "fi", "sw", "d3/f", "pkg9", "x"] {
        precondition(FileIndex.rank(many.map(FileIndex.Entry.init), q, limit: 50) == Ripgrep.rank(many, q, limit: 50), "rank parity \(q)")
    }

    // several open folders: shown paths start with the folder's name (unique), and map back to the file
    let two = Folders([URL(fileURLWithPath: "/w/app"), URL(fileURLWithPath: "/x/app"), URL(fileURLWithPath: "/w/app/inner")])
    precondition(two.labels == ["app", "app (2)", "inner"], "unique labels: \(two.labels)")
    let clash = Folders([URL(fileURLWithPath: "/w/app"), URL(fileURLWithPath: "/x/app"), URL(fileURLWithPath: "/y/app (2)")])
    precondition(Set(clash.labels).count == 3 && clash.url(clash.rel("/y/app (2)/f.go"))?.path == "/y/app (2)/f.go", "a folder named like a label still maps back: \(clash.labels)")
    precondition(two.rel("/x/app/main.go") == "app (2)/main.go" && two.rel("/w/app/inner/a.go") == "inner/a.go", "deepest folder names the path")
    precondition(two.url("app (2)/main.go")?.path == "/x/app/main.go" && two.url("app/main.go")?.path == "/w/app/main.go", "back to the file")
    let one = Folders([URL(fileURLWithPath: "/w/app")])
    precondition(one.rel("/w/app/src/a.go") == "src/a.go" && one.url("src/a.go")?.path == "/w/app/src/a.go", "one folder: paths as before")
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("lide-folders-\(getpid())").resolvingSymlinksInPath()
    let fa = tmp.appendingPathComponent("alpha"), fb = tmp.appendingPathComponent("beta")
    for d in [fa, fb] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
    try? "x\n".write(to: fa.appendingPathComponent("a.go"), atomically: true, encoding: .utf8)
    try? "needle\n".write(to: fb.appendingPathComponent("b.go"), atomically: true, encoding: .utf8)
    defer { try? fm.removeItem(at: tmp) }
    let both = Folders([fa, fb])
    if Ripgrep.exe != nil {
        precondition(FileIndex.list(both).map(\.path) == ["alpha/a.go", "beta/b.go"], "go to file lists every folder: \(FileIndex.list(both).map(\.path))")
        let hitRun = RgRun()
        var hits: [Hit] = [], done = false
        hitRun.start(Ripgrep.textArgs("needle", roots: both.paths), parse: { Ripgrep.parse($0, rel: both.rel) }, onBatch: { hits += $0; return true }, onEnd: { _ in done = true })
        spin(5) { done }
        precondition(hits.map(\.path) == ["beta/b.go"] && both.url(hits[0].path)?.path == fb.appendingPathComponent("b.go").path, "find in files searches every folder: \(hits.map(\.path))")
        let sub = fa.appendingPathComponent("sub")
        try? fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try? "y\n".write(to: sub.appendingPathComponent("c.go"), atomically: true, encoding: .utf8)
        let nested = FileIndex.list(Folders([fa, sub])).map(\.path)
        precondition(nested == ["alpha/a.go", "sub/c.go"], "a folder inside another open folder lists its files once: \(nested)")
    } else { print("folders search: SKIPPED (no rg)") }

    // a partial line across two reads is joined, parse runs per line, batches arrive on main
    let rg = RgRun()
    var lines: [String] = [], ended = false, endErr: String?
    rg.start(["-c", "printf 'ab'; sleep 0.2; printf 'c\\nd\\n'"], exe: "/bin/sh", parse: { String(decoding: $0, as: UTF8.self) },
             onBatch: { lines += $0; return true }, onEnd: { endErr = $0; ended = true })
    spin(3) { ended }
    precondition(ended && endErr == nil && lines == ["abc", "d"], "stream: \(lines) \(String(describing: endErr))")

    // a new query cancels the old run: nothing from the old one arrives, its end never fires
    var oldLines: [String] = [], oldEnded = false, newLines: [String] = [], newEnded = false
    rg.start(["-c", "sleep 0.3; echo old"], exe: "/bin/sh", parse: { String(decoding: $0, as: UTF8.self) },
             onBatch: { oldLines += $0; return true }, onEnd: { _ in oldEnded = true })
    rg.start(["-c", "echo new"], exe: "/bin/sh", parse: { String(decoding: $0, as: UTF8.self) },
             onBatch: { newLines += $0; return true }, onEnd: { _ in newEnded = true })
    spin(3) { newEnded }
    spin(0.6)
    precondition(newEnded && newLines == ["new"], "new run: \(newLines)")
    precondition(oldLines.isEmpty && !oldEnded, "old run leaked: \(oldLines) \(oldEnded)")

    // cancel() mid-stream stops delivery
    var late: [String] = [], lateEnded = false
    rg.start(["-c", "echo a; sleep 0.3; echo b"], exe: "/bin/sh", parse: { String(decoding: $0, as: UTF8.self) },
             onBatch: { late += $0; return true }, onEnd: { _ in lateEnded = true })
    spin(0.15) { !late.isEmpty }
    rg.cancel()
    spin(0.6)
    precondition(late == ["a"] && !lateEnded, "cancel: \(late) \(lateEnded)")
    print("search selftest ok")
}
