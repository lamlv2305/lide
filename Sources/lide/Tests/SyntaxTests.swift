import AppKit

/// Tests for packs, the Doc tree-sitter session, the edit feed to LSP, and the data-safety rules of open.
func syntaxSelfTest() {
    for (ext, want) in [("go", Lang.go), ("rs", .rust), ("js", .js), ("mjs", .js), ("cjs", .js), ("jsx", .jsx), ("ts", .ts), ("tsx", .tsx),
                        ("md", .md), ("json", .json), ("yaml", .yaml), ("yml", .yaml), ("GO", .go),
                        ("swift", .swift), ("h", .c), ("hpp", .cpp), ("py", .python), ("sol", .solidity), ("java", .java), ("lua", .lua), ("rb", .ruby), ("zig", .zig), ("sh", .bash)] {
        precondition(LanguagePack.forExtension(ext)?.lang == want, "pack for .\(ext)")
    }
    precondition(LanguagePack.forExtension("txt") == nil && Lang(URL(fileURLWithPath: "/x/Makefile")) == nil, "unknown extension has no pack")
    precondition(Lang.rust.server?.cmd == "rust-analyzer" && Lang.tsx.lspId == "typescriptreact" && Lang.md.server == nil, "pack fields")
    precondition(Lang.swift.server?.cmd == "sourcekit-lsp" && Lang.python.server != nil && Lang.bash.lspId == "shellscript", "new packs")

    // servers.json: a new file type, a built-in replaced, the status bar's pick wins, broken files
    let savedUser = UserServers.list
    let (ex, exErr) = UserServers.parse(Data(UserServers.example.utf8))
    precondition(exErr == nil && ex.count == 1 && ex[0].command == "buf" && ex[0].args == ["lsp", "serve"], "example parses: \(String(describing: exErr))")
    UserServers.list = ex + [UserServer(name: nil, extensions: [".TS"], command: "~/bin/vtsls", args: nil, languageId: "typescript", lineComment: nil)]
    let proto = Doc(url: URL(fileURLWithPath: "/tmp/a.proto"), text: "")
    precondition(proto.lang == nil && proto.server?.cmd == "buf" && proto.server?.args == ["lsp", "serve"] && proto.lspId == "proto"
                 && proto.lineComment == "//" && proto.langName == "Protobuf", "user server for a new file type")
    let tsDoc = Doc(url: URL(fileURLWithPath: "/tmp/a.ts"), text: "")
    precondition(tsDoc.server?.cmd == "~/bin/vtsls" && tsDoc.server?.args == [] && tsDoc.lspId == "typescript" && tsDoc.lineComment == "//"
                 && tsDoc.langName == "TypeScript", "user server replaces a built-in one")
    tsDoc.lang = .js
    precondition(tsDoc.server?.cmd == "typescript-language-server" && tsDoc.lspId == "javascript", "a language picked from the status bar wins")
    precondition(Doc(url: URL(fileURLWithPath: "/tmp/a.go"), text: "").server?.cmd == "gopls" && Doc(url: URL(fileURLWithPath: "/tmp/a.kt"), text: "").server == nil, "others untouched")
    UserServers.list = savedUser
    // ~/.config/lide/lsp/<language>.json: built-in defaults, a file's keys win, one file per server family, broken files not used
    precondition(ServerSettings.defaults.values.allSatisfy { ServerSettings.parse(Data($0.utf8)).1 == nil }, "default server settings parse")
    precondition(ServerSettings.names("typescript-language-server") == ["typescript"] && ServerSettings.names("clangd") == ["c"] && ServerSettings.names("gopls") == ["go"], "file names")
    let savedSet = ServerSettings.user, savedDir = ServerSettings.dir
    ServerSettings.user = [:]
    precondition(ServerSettings.for("gopls")["staticcheck"] as? Bool == true && ServerSettings.for("nope").isEmpty, "gopls staticcheck on by default")
    let setDir = FileManager.default.temporaryDirectory.appendingPathComponent("lide-lsp-settings-\(getpid())")
    try? FileManager.default.createDirectory(at: setDir, withIntermediateDirectories: true)
    ServerSettings.dir = setDir
    try? #"{"staticcheck": false}"#.write(to: setDir.appendingPathComponent("go.json"), atomically: true, encoding: .utf8)
    try? #"{"tsserver": {"logVerbosity": "off"}}"#.write(to: setDir.appendingPathComponent("typescript.json"), atomically: true, encoding: .utf8)
    try? "[1".write(to: setDir.appendingPathComponent("rust.json"), atomically: true, encoding: .utf8)
    precondition(ServerSettings.load() && !ServerSettings.load(), "loads once, then nothing changed")
    precondition(ServerSettings.for("gopls")["staticcheck"] as? Bool == false && ServerSettings.for("gopls")["analyses"] != nil
                 && ServerSettings.for("typescript-language-server")["tsserver"] != nil, "a file's keys win, the rest stays")
    precondition(ServerSettings.errors == ["rust": "not valid JSON"] && ServerSettings.for("rust-analyzer").isEmpty, "a broken file is not used: \(ServerSettings.errors)")
    try? FileManager.default.removeItem(at: setDir)
    ServerSettings.dir = savedDir
    ServerSettings.user = savedSet
    precondition(ServerSettings.parse(Data("[]".utf8)).1 == "must be an object of settings", "bad server settings file")
    precondition(UserServers.parse(Data(#"[{"extensions": ["kt"]}]"#.utf8)).1 == #"entry [0] has no "command""#, "missing key")
    precondition(UserServers.parse(Data(#"[{"extensions": "kt", "command": "k", "languageId": "kotlin"}]"#.utf8)).1 == "wrong type at [0].extensions", "wrong type")
    precondition(UserServers.parse(Data("{".utf8)).1?.hasPrefix("not valid JSON") == true && UserServers.parse(Data("{}".utf8)).1 == "the file must be a list of servers", "not a list")
    precondition(LSPHub.shared.find("/bin/sh") == "/bin/sh" && LSPHub.shared.find("/nope/sh") == nil, "full path command")
    func spin(_ secs: Double, until ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: secs)
        while !ok() && Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
    }
    func caps(_ t: TSDoc, _ s: NSString) -> String { t.highlight(NSRange(location: 0, length: s.length)).map { "\($0.0.location),\($0.0.length),\($0.1)" }.joined(separator: ";") }

    // a real Doc: edits reach tree-sitter and the LSP feed in the form t3's shadow expects
    let doc = Doc(url: URL(fileURLWithPath: "/tmp/x.go"), text: "package x\n\nfunc a() int {\n\treturn 1\n}\n\nfunc b() string {\n\treturn \"s\"\n}\n")
    var ready = false
    doc.startSyntax { ready = true }
    spin(10) { ready }
    precondition(ready && doc.syntax.ts != nil, "first parse")
    let shadow = LSPShadow(doc.ns.copy() as! NSString, version: 1)
    var fed = 0
    doc.editHook = { r, d, t in
        fed += 1
        precondition(shadow.applyEdit(edited: r, delta: d, text: t) != nil, "shadow refused edit \(r) \(d)")
    }
    let area = EditorArea()
    doc.textView.delegate = area
    let ts = doc.textView.textStorage!
    func check(_ what: String) {
        precondition(shadow.text as String == ts.string, "LSP shadow drifted after \(what)")
        precondition(doc.starts == lineStarts(ts.string), "line starts drifted after \(what)")
        let s = ts.mutableString.copy() as! NSString
        precondition(caps(doc.syntax.ts!, s) == caps(TSDoc(.go, text: s), s), "tree-sitter drifted after \(what)")
    }
    let tv = doc.textView
    ts.replaceCharacters(in: NSRange(location: 0, length: 0), with: "// top\n")
    check("insert line")
    let a = ts.mutableString.range(of: "func a() int {\n\treturn 1\n}\n\n")
    ts.replaceCharacters(in: a, with: "") // multi-line delete
    check("multi-line delete")
    ts.beginEditing() // batched: two replaces, one didProcessEditing
    ts.replaceCharacters(in: ts.mutableString.range(of: "string"), with: "int")
    ts.replaceCharacters(in: ts.mutableString.range(of: "\"s\""), with: "42")
    ts.endEditing()
    check("batched replace")
    let at = ts.mutableString.range(of: "42").location
    tv.insertText("77", replacementRange: NSRange(location: at, length: 0))
    spin(0.02) { false }
    check("typing")
    // undo is a plain reverse replace on the storage (headless, the text view registers no undo): same edit path
    ts.replaceCharacters(in: NSRange(location: at, length: 2), with: "")
    check("undo")
    ts.replaceCharacters(in: NSRange(location: at, length: 0), with: "77")
    check("redo")
    precondition(fed >= 6, "edits fed: \(fed)")
    var rng = SystemRandomNumberGenerator()
    for i in 0..<200 { // random edits, including ones that break the syntax
        let len = ts.length, loc = Int.random(in: 0...len, using: &rng), del = Int.random(in: 0...min(4, len - loc), using: &rng)
        ts.replaceCharacters(in: NSRange(location: loc, length: del), with: ["", "x", "\n", "{", "}", "\"", "a\nb", "func "].randomElement(using: &rng)!)
        if i % 10 == 0 { check("random edit \(i)") }
    }
    check("random edits")

    // data safety: invalid UTF-8 opens read-only and is never written back; a file that shrinks while loading does not crash
    var alerts: [String] = []
    alertSink = { alerts.append($0) }
    Bench.active = true // no LSP in tests
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-selftest-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir); alertSink = nil }
    let host = EditorArea()
    func open(_ name: String, _ data: Data) -> Doc {
        let u = dir.appendingPathComponent(name)
        try? data.write(to: u)
        host.open(u)
        let d = host.current!
        spin(20) { d.loaded }
        precondition(d.loaded, "\(name) loaded")
        return d
    }
    let bad = Data([0x61, 0x0A, 0xFF, 0xFE, 0x0A])
    let d1 = open("bad.txt", bad)
    precondition(d1.readOnlyReason != nil && !d1.textView.isEditable, "invalid UTF-8 opens read-only")
    host.saveCurrent()
    precondition(alerts.last?.contains("read-only") == true && (try? Data(contentsOf: dir.appendingPathComponent("bad.txt"))) == bad, "save refused, bytes untouched")
    var big = Data(repeating: 0x61, count: 40) + Data([0x0A]) // 3 MB of lines, one bad byte in a later slice
    while big.count < 3_000_000 { big += big.prefix(big.count) }
    big.append(contentsOf: [0x62, 0xFF, 0x0A])
    let d2 = open("big-bad.txt", big)
    precondition(d2.readOnlyReason != nil && d2.textView.textStorage!.length == big.count, "invalid byte in a later slice")
    let good = Data(big.prefix(3_000_000))
    let u3 = dir.appendingPathComponent("shrink.txt")
    try? good.write(to: u3)
    host.open(u3)
    let d3 = host.current!
    if let fh = try? FileHandle(forWritingTo: u3) { try? fh.truncate(atOffset: 10); try? fh.close() } // gone while loading: mapped reads would SIGBUS
    spin(20) { d3.loaded }
    precondition(d3.loaded && d3.readOnlyReason == nil, "file shrank during load")
    let d4 = open("ok.txt", Data("héllo\n".utf8))
    precondition(d4.readOnlyReason == nil && d4.textView.isEditable, "valid UTF-8 stays editable")
    // big regex-colored files: the paint window starts at a block comment or fence that opened above it
    let cOpen = "int a;\n/* start\n" + String(repeating: "x\n", count: 1000) as NSString
    precondition(EditorArea.blockStart(cOpen, before: cOpen.length - 2, lang: .c) == 7, "open /* above the window")
    let cShut = "/* a */\nint b;\n" as NSString
    precondition(EditorArea.blockStart(cShut, before: cShut.length, lang: .cpp) == cShut.length, "closed comment: no change")
    let md = "# t\n```go\ncode\n```\ntext\n```\nmore\n" as NSString
    precondition(EditorArea.blockStart(md, before: md.length, lang: .md) == md.range(of: "```\nmore").location, "open fence above the window")
    precondition(EditorArea.blockStart(md, before: md.range(of: "text").location, lang: .md) == md.range(of: "text").location, "closed fence: no change")
    editorUISelfTest()
    print("syntax selftest ok")
}
