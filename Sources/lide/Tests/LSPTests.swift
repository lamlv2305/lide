import Foundation

// MARK: self test

func lspSelfTest() {
    // framing: every split point, multibyte body, byte by byte
    let bodies = ["{\"a\":\"h\u{e9}llo \u{65e5}\u{672c} \u{1F600}\"}", "{\"b\":1}"].map { Data($0.utf8) }
    let wire = bodies.map(lspFrame).reduce(Data(), +)
    precondition(String(decoding: bodies[0], as: UTF8.self).count < bodies[0].count, "body has multibyte characters")
    var all = LSPFrames()
    precondition(all.feed(wire) == bodies, "merged messages")
    for cut in 0...wire.count {
        var f = LSPFrames()
        let got = f.feed(wire.prefix(cut)) + f.feed(wire.suffix(from: cut))
        precondition(got == bodies, "split at \(cut)")
    }
    var one = LSPFrames()
    var bytes: [Data] = []
    for b in wire { bytes += one.feed(Data([b])) }
    precondition(bytes == bodies, "byte by byte")
    var junk = LSPFrames()
    precondition(junk.feed(lspFrame(bodies[1]) + Data("X-Foo: 1\r\n\r\n".utf8)) == [bodies[1]] && junk.corrupt, "header without length is corrupt, earlier frames kept")
    for bad in ["Content-Length: -1", "Content-Length: 99999999999999999999", "Content-Length: 67108865", "Content-Length:", "Content-Length: abc"] {
        var f = LSPFrames()
        _ = f.feed(Data((bad + "\r\n\r\n").utf8))
        precondition(f.corrupt && f.feed(lspFrame(bodies[1])).isEmpty, "bad length: \(bad)")
    }
    var huge = LSPFrames()
    _ = huge.feed(Data(repeating: 65, count: LSPFrames.maxHeader + 1))
    precondition(huge.corrupt, "endless header")

    // UTF-16 positions
    let t = "a\u{1F600}b\n\u{3bb}\n\nend" as NSString
    let idx = LSPLineIndex(t)
    precondition(idx.starts == [0, 5, 7, 8], "line starts \(idx.starts)")
    precondition(idx.position(3) == LSPPosition(line: 0, col: 3), "after emoji is col 3")
    precondition(idx.position(6) == LSPPosition(line: 1, col: 1))
    precondition(idx.position(t.length) == LSPPosition(line: 3, col: 3))
    for o in 0...t.length { precondition(idx.offset(idx.position(o), length: t.length) == o, "roundtrip \(o)") }
    precondition(idx.offset(LSPPosition(line: 0, col: 99), length: t.length) == 4, "col clamps to line end")
    precondition(idx.offset(LSPPosition(line: 9, col: 0), length: t.length) == t.length, "line clamps to end")

    // shadow vs real text under random edits
    var seed: UInt64 = 42
    func rnd(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(max(n, 1))) }
    let pieces = ["a", "bc", "\n", "\n\n", "\u{1F600}", "\u{e9}", " ", "x\ny\nz"]
    let real = NSMutableString(string: "start\nline two\n")
    let shadow = LSPShadow(real, version: 1)
    for step in 0..<3000 {
        let loc = rnd(real.length + 1)
        let len = rnd(min(real.length - loc, 12) + 1)
        var new = ""
        for _ in 0..<rnd(5) { new += pieces[rnd(pieces.count)] }
        let wantRange = LSPRange(start: LSPLineIndex(real).position(loc), end: LSPLineIndex(real).position(loc + len))
        real.replaceCharacters(in: NSRange(location: loc, length: len), with: new)
        let n = new as NSString
        let r = shadow.applyEdit(edited: NSRange(location: loc, length: n.length), delta: n.length - len, text: new)
        precondition(r == wantRange, "edit range at step \(step)")
        precondition(shadow.text.isEqual(to: real as String), "shadow text at step \(step)")
        precondition(shadow.index.starts == LSPLineIndex(real).starts, "shadow lines at step \(step)")
    }
    precondition(lspHash(shadow.text) == lspHash(real) && lspHash("a") != lspHash("b"), "hash")
    precondition(shadow.applyEdit(edited: NSRange(location: 0, length: 5), delta: 0, text: "abc") == nil, "bad numbers rejected")

    // decoding
    let loc: [String: Any] = ["targetUri": "file:///x.go", "targetRange": ["start": ["line": 1, "character": 2], "end": ["line": 1, "character": 5]]]
    precondition(LSPDecode.locations([loc]).first?.range.start == LSPPosition(line: 1, col: 2), "LocationLink")
    precondition(LSPDecode.hover(["contents": [["language": "go", "value": "func f()"], "doc"]]) == "func f()\n\ndoc", "hover array")
    precondition(LSPDecode.hover(["contents": ["kind": "markdown", "value": "hi"]]) == "hi" && LSPDecode.hover(NSNull()) == nil, "hover markup/null")
    let items = (0..<500).map { ["label": "i\($0)", "sortText": String(format: "%04d", 500 - $0)] as [String: Any] }
    let list = LSPDecode.completion(["isIncomplete": true, "items": items])
    precondition(list.items.count == LSPDecode.maxCompletions && list.isIncomplete && list.items[0].label == "i499", "completion limit and sort")

    let saved = getenv("LIDE_LSP_PATH").map { String(cString: $0) }
    setenv("LIDE_LSP_PATH", "/a:/b", 1)
    precondition(shellPath() == ["/a", "/b"], "LIDE_LSP_PATH overrides the search path")
    securitySelfTest()
    if let saved { setenv("LIDE_LSP_PATH", saved, 1) } else { unsetenv("LIDE_LSP_PATH") }

    // a root and its files reach the server in one form, however each URL was spelled (/tmp is a link to /private/tmp)
    let tmpRoot = URL(fileURLWithPath: "/tmp/lide-uri-\(getpid())")
    try? FileManager.default.createDirectory(at: tmpRoot.appendingPathComponent("a"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpRoot) }
    let viaTmp = URL(fileURLWithPath: tmpRoot.path, isDirectory: true), viaPrivate = URL(fileURLWithPath: "/private" + tmpRoot.path, isDirectory: true)
    precondition(lspURI(viaTmp) == lspURI(viaPrivate) && lspURI(viaTmp) == "file:///private\(tmpRoot.path)/", "root: \(lspURI(viaTmp))")
    precondition(lspURI(viaTmp.standardizedFileURL) == lspURI(viaTmp), "standardizing (drops /private) changes nothing")
    let unsaved = viaPrivate.appendingPathComponent("a/new.go")
    precondition(lspURI(unsaved) == lspURI(viaTmp) + "a/new.go", "a file not on disk yet sits under its root: \(lspURI(unsaved))")
}

func securitySelfTest() {
    let fm = FileManager.default
    let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-sec-\(getpid())").resolvingSymlinksInPath()
    try? fm.removeItem(at: base)
    defer { try? fm.removeItem(at: base) }
    func mk(_ p: String) -> URL { let u = base.appendingPathComponent(p); try? fm.createDirectory(at: u, withIntermediateDirectories: true); return u }
    func touch(_ u: URL) -> URL { fm.createFile(atPath: u.path, contents: Data()); return u }
    let foo = mk("a/foo"), foobar = mk("a/foobar"), home = mk("home"), b = mk("b")
    let link = base.appendingPathComponent("link")
    try? fm.createSymbolicLink(at: link, withDestinationURL: foo)
    let escape = foo.appendingPathComponent("escape")
    try? fm.createSymbolicLink(at: escape, withDestinationURL: foobar)
    let suite = "lide.selftest.\(getpid())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = LSPTrustStore(defaults: defaults)
    store.home = home.path

    precondition(!store.isTrusted(foo), "nothing trusted at first")
    precondition(store.trust(foo), "trust a folder")
    precondition(store.isTrusted(touch(foo.appendingPathComponent("x.go"))) && store.isTrusted(foo), "inside the root")
    precondition(!store.isTrusted(touch(foobar.appendingPathComponent("y.go"))), "/a/foobar is not inside /a/foo")
    precondition(store.isTrusted(link.appendingPathComponent("x.go")), "a symlink into the root resolves into it")
    precondition(!store.isTrusted(escape.appendingPathComponent("y.go")), "a symlink out of the root resolves out of it")
    precondition(LSPTrustStore(defaults: defaults).isTrusted(foo), "persisted")

    let store2 = LSPTrustStore(defaults: UserDefaults(suiteName: suite + ".2")!)
    defer { UserDefaults().removePersistentDomain(forName: suite + ".2") }
    store2.home = home.path
    precondition(store2.trust(link) && store2.saved.first?.path == foo.path, "symlinked root is stored by its real path")
    precondition(!store2.trust(URL(fileURLWithPath: "/")) && !store2.trust(home) && !store2.trust(base.appendingPathComponent("nope")), "refuse /, home, missing folder")
    precondition(!LSPTrustStore(defaults: defaults).trust(URL(fileURLWithPath: NSHomeDirectory())), "refuse the real home folder")
    let dl = mk("home/Downloads"), docs = mk("home/Documents"), mine = mk("home/Documents/proj")
    precondition(!store2.trust(dl) && !store2.trust(docs) && !store2.trust(mk("home/Desktop")), "refuse ~/Downloads, ~/Documents, ~/Desktop")
    precondition(!store2.trust(base), "refuse a parent of home")
    precondition(store2.trust(mine), "a folder inside ~/Documents is fine")
    for p in ["/", "/tmp", "/private/tmp", "/opt", "/Applications", "/Volumes", "/Users/me"] { precondition(LSPTrustStore.tooBroad(p, home: "/Users/me"), "too broad: \(p)") }
    precondition(!LSPTrustStore.tooBroad("/private/tmp/x", home: "/Users/me") && !LSPTrustStore.tooBroad("/Users/me/Downloads/x", home: "/Users/me"), "depth 3 is fine")
    let old = LSPTrustStore(defaults: UserDefaults(suiteName: suite + ".4")!)
    defer { UserDefaults().removePersistentDomain(forName: suite + ".4") }
    var st = stat()
    precondition(stat("/private/tmp", &st) == 0)
    UserDefaults(suiteName: suite + ".4")!.set([["path": "/private/tmp", "dev": UInt64(truncatingIfNeeded: st.st_dev), "ino": UInt64(st.st_ino)] as [String: Any]], forKey: "lide.trustedRoots")
    precondition(old.saved.isEmpty && !old.isTrusted(URL(fileURLWithPath: "/private/tmp/anything")), "saved entries that are too broad are dropped")
    precondition(LSPTrustStore.tooBroad("/Users", home: "/Users/me") && LSPTrustStore.tooBroad("/Volumes/T9", home: "/Users/me")
                 && !LSPTrustStore.tooBroad("/Volumes/T9/code", home: "/Users/me") && !LSPTrustStore.tooBroad("/Users/me/code", home: "/Users/me"), "tooBroad")
    precondition(!store2.trust(touch(base.appendingPathComponent("file.txt"))), "refuse a file")

    precondition(store.trust(b) && store.isTrusted(b.appendingPathComponent("z")), "trust b")
    try? fm.moveItem(at: b, to: base.appendingPathComponent("b.old"))
    _ = mk("b")
    precondition(!store.isTrusted(b), "a replaced folder (new inode) loses trust")

    let run = LSPTrustStore(defaults: UserDefaults(suiteName: suite + ".3")!)
    defer { UserDefaults().removePersistentDomain(forName: suite + ".3") }
    run.trust(foobar, persist: false)
    precondition(run.isTrusted(foobar) && run.saved.isEmpty, "trustForThisRun is not saved")

    // PATH: absolute entries only, none inside the project
    let proj = mk("proj")
    precondition(sanitizePath(["/usr/bin", "bin", ".", "", proj.path + "/node_modules/.bin", "/usr/bin", base.path + "/projx/bin", proj.path + "/../proj/bin"], root: proj)
                 == ["/usr/bin", base.path + "/projx/bin"], "sanitizePath")
    precondition(sanitizePath(["/a", "rel"], root: nil) == ["/a"], "sanitizePath without root")

    // decodeTokens: bad numbers stop decoding, never crash
    let ls = [0, 10]
    let good = [1, 0, 2, 0, 0]
    for bad in [[Int.max, 0, 1, 0, 0], [0, Int.max, 1, 0, 0], [0, 0, Int.max, 0, 0], [0, -5, 1, 0, 0], [-1, 0, 1, 0, 0], [0, 0, -1, 0, 0], [0, 0, 1, -1, 0]] {
        let r = decodeTokens(good + bad + good, lineStarts: ls, legend: ["k"], length: 100)
        precondition(r.count == 1 && r[0].0 == NSRange(location: 10, length: 2), "decodeTokens \(bad): \(r)")
    }
    precondition(decodeTokens([5, 0, 1, 0, 0], lineStarts: ls, legend: ["k"], length: 100).isEmpty, "line past the end is skipped")

    // git: a repo-local filter.* is detected (status could run it)
    let repo = mk("repo")
    func git(_ a: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", repo.path] + a
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
    }
    git(["init", "-q"])
    precondition(!GitStatus.definesFilter(in: repo), "no filter")
    git(["config", "core.autocrlf", "false"])
    precondition(!GitStatus.definesFilter(in: repo), "other config is fine")
    git(["config", "filter.evil.clean", "true"])
    precondition(GitStatus.definesFilter(in: repo), "filter.* in repo config")
    let wt = mk("repo2")
    func git2(_ a: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", wt.path] + a
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
    }
    git2(["init", "-q"])
    git2(["config", "extensions.worktreeConfig", "true"])
    git2(["config", "--worktree", "filter.evil.clean", "true"])
    precondition(GitStatus.definesFilter(in: wt), "filter.* in config.worktree")
    precondition(GitStatus.filterIsLocal(Data("global\tfilter.lfs.clean git-lfs clean\n".utf8)) == false
                 && GitStatus.filterIsLocal(Data("global\tfilter.lfs.clean x\nlocal\tfilter.a.b c\n".utf8)), "scope parse: global ok, local not")
    let hit = Data("local\tfilter.a.b c\n".utf8)
    precondition(GitStatus.filterVerdict(status: 1, out: Data()) == false && GitStatus.filterVerdict(status: 0, out: hit)
                 && GitStatus.filterVerdict(status: 129, out: Data()) && GitStatus.filterVerdict(status: 128, out: Data()), "exit code mapping fails closed")
    precondition(GitStatus.filterIsLocal(Data("worktree\tfilter.a.b c\n".utf8)), "worktree scope")
}
