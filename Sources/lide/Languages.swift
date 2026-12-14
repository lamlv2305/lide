import AppKit

/// A language server lide knows: how to run it, and how to get it (from the server's official docs).
struct ServerSpec: Equatable {
    let cmd: String
    let args: [String]
    let install: String? // the official install command; nil when the docs give none (then only the link)
    let url: String // official install / docs page
}

extension ServerSpec {
    static let gopls = ServerSpec(cmd: "gopls", args: [], install: "go install golang.org/x/tools/gopls@latest", url: "https://go.dev/gopls/")
    static let rustAnalyzer = ServerSpec(cmd: "rust-analyzer", args: [], install: "rustup component add rust-analyzer", url: "https://rust-analyzer.github.io/book/installation.html")
    static let tsls = ServerSpec(cmd: "typescript-language-server", args: ["--stdio"], install: "npm install -g typescript-language-server typescript",
                                 url: "https://github.com/typescript-language-server/typescript-language-server")
    static let yamlls = ServerSpec(cmd: "yaml-language-server", args: ["--stdio"], install: "npm install -g yaml-language-server", url: "https://github.com/redhat-developer/yaml-language-server")
    static let sourcekit = ServerSpec(cmd: "sourcekit-lsp", args: [], install: nil, url: "https://github.com/swiftlang/sourcekit-lsp") // comes with Xcode and swift.org toolchains
    static let clangd = ServerSpec(cmd: "clangd", args: [], install: "brew install llvm", url: "https://clangd.llvm.org/installation")
    static let basedpyright = ServerSpec(cmd: "basedpyright-langserver", args: ["--stdio"], install: "brew install basedpyright",
                                         url: "https://docs.basedpyright.com/latest/installation/command-line-and-language-server/")
    static let pyright = ServerSpec(cmd: "pyright-langserver", args: ["--stdio"], install: "npm install -g pyright", url: "https://github.com/microsoft/pyright/blob/main/docs/installation.md")
    static let pylsp = ServerSpec(cmd: "pylsp", args: [], install: "pip install python-lsp-server", url: "https://github.com/python-lsp/python-lsp-server")
    static let solidity = ServerSpec(cmd: "nomicfoundation-solidity-language-server", args: ["--stdio"], install: "npm install @nomicfoundation/solidity-language-server -g",
                                     url: "https://github.com/NomicFoundation/hardhat-vscode/tree/main/server")
    // ponytail: the Homebrew wrapper picks its own -data folder (by folder name); pass -data per project if two projects with one name clash
    static let jdtls = ServerSpec(cmd: "jdtls", args: [], install: "brew install jdtls", url: "https://github.com/eclipse-jdtls/eclipse.jdt.ls")
    static let luals = ServerSpec(cmd: "lua-language-server", args: [], install: "brew install lua-language-server", url: "https://luals.github.io/#other-install")
    static let rubyLsp = ServerSpec(cmd: "ruby-lsp", args: [], install: "gem install ruby-lsp", url: "https://shopify.github.io/ruby-lsp/")
    static let zls = ServerSpec(cmd: "zls", args: [], install: nil, url: "https://zigtools.org/zls/install/") // the version must match your Zig
    static let bashls = ServerSpec(cmd: "bash-language-server", args: ["start"], install: "npm i -g bash-language-server", url: "https://github.com/bash-lsp/bash-language-server")
}

/// One table drives everything per language: file extensions, LSP, tree-sitter grammar, comments, indent.
/// Language packs are compiled in; there is no plugin loading.
struct LanguagePack {
    let lang: Lang
    let extensions: [String]
    let lspId: String
    let servers: [ServerSpec] // in order of preference: the first one installed is used
    let ts: TSLang? // nil: no grammar (md, json, yaml use the regex colors in Highlight.swift; others get colors from their server, if it sends them)
    let lineComment: String?
    let indent: Int? // default indent when the file shows none: 0 = tab, n = n spaces, nil = the user's setting

    static let table: [LanguagePack] = [
        LanguagePack(lang: .go, extensions: ["go"], lspId: "go", servers: [.gopls], ts: .go, lineComment: "//", indent: 0),
        LanguagePack(lang: .rust, extensions: ["rs"], lspId: "rust", servers: [.rustAnalyzer], ts: .rust, lineComment: "//", indent: 4),
        LanguagePack(lang: .js, extensions: ["js", "mjs", "cjs"], lspId: "javascript", servers: [.tsls], ts: .js, lineComment: "//", indent: 2),
        LanguagePack(lang: .jsx, extensions: ["jsx"], lspId: "javascriptreact", servers: [.tsls], ts: .jsx, lineComment: "//", indent: 2),
        LanguagePack(lang: .ts, extensions: ["ts", "mts", "cts"], lspId: "typescript", servers: [.tsls], ts: .ts, lineComment: "//", indent: 2),
        LanguagePack(lang: .tsx, extensions: ["tsx"], lspId: "typescriptreact", servers: [.tsls], ts: .tsx, lineComment: "//", indent: 2),
        LanguagePack(lang: .md, extensions: ["md", "markdown"], lspId: "markdown", servers: [], ts: nil, lineComment: nil, indent: nil),
        LanguagePack(lang: .json, extensions: ["json", "jsonc"], lspId: "json", servers: [], ts: nil, lineComment: nil, indent: 2),
        LanguagePack(lang: .yaml, extensions: ["yaml", "yml"], lspId: "yaml", servers: [.yamlls], ts: nil, lineComment: "#", indent: 2),
        LanguagePack(lang: .swift, extensions: ["swift"], lspId: "swift", servers: [.sourcekit], ts: nil, lineComment: "//", indent: nil),
        LanguagePack(lang: .c, extensions: ["c", "h"], lspId: "c", servers: [.clangd], ts: nil, lineComment: "//", indent: nil),
        LanguagePack(lang: .cpp, extensions: ["cc", "cpp", "cxx", "hh", "hpp", "hxx"], lspId: "cpp", servers: [.clangd], ts: nil, lineComment: "//", indent: nil),
        LanguagePack(lang: .python, extensions: ["py", "pyi"], lspId: "python", servers: [.basedpyright, .pyright, .pylsp], ts: nil, lineComment: "#", indent: 4),
        LanguagePack(lang: .solidity, extensions: ["sol"], lspId: "solidity", servers: [.solidity], ts: nil, lineComment: "//", indent: 4),
        LanguagePack(lang: .java, extensions: ["java"], lspId: "java", servers: [.jdtls], ts: nil, lineComment: "//", indent: 4),
        LanguagePack(lang: .lua, extensions: ["lua"], lspId: "lua", servers: [.luals], ts: nil, lineComment: "--", indent: nil),
        LanguagePack(lang: .ruby, extensions: ["rb", "rake", "gemspec"], lspId: "ruby", servers: [.rubyLsp], ts: nil, lineComment: "#", indent: 2),
        LanguagePack(lang: .zig, extensions: ["zig"], lspId: "zig", servers: [.zls], ts: nil, lineComment: "//", indent: 4),
        LanguagePack(lang: .bash, extensions: ["sh", "bash"], lspId: "shellscript", servers: [.bashls], ts: nil, lineComment: "#", indent: nil),
    ]
    private static let byExtension: [String: LanguagePack] = Dictionary(table.flatMap { p in p.extensions.map { ($0, p) } }) { a, _ in a }
    private static let byLang: [Lang: LanguagePack] = Dictionary(uniqueKeysWithValues: table.map { ($0.lang, $0) })

    static func forExtension(_ ext: String) -> LanguagePack? { byExtension[ext.lowercased()] }
    static func of(_ l: Lang) -> LanguagePack { byLang[l]! }

    /// Every known server once, with the languages it serves (Settings).
    static var allServers: [(spec: ServerSpec, langs: [Lang])] {
        var out: [(spec: ServerSpec, langs: [Lang])] = []
        for p in table { for s in p.servers {
            if let i = out.firstIndex(where: { $0.spec == s }) { out[i].langs.append(p.lang) } else { out.append((s, [p.lang])) }
        } }
        return out
    }
}

/// A thin name for a pack; the rest of the editor keeps asking it for lspId and server.
enum Lang: Hashable, CaseIterable {
    case go, rust, js, jsx, ts, tsx, md, json, yaml, swift, c, cpp, python, solidity, java, lua, ruby, zig, bash

    init?(_ url: URL) {
        guard let p = LanguagePack.forExtension(url.pathExtension) else { return nil }
        self = p.lang
    }

    var pack: LanguagePack { LanguagePack.of(self) }
    var lspId: String { pack.lspId }
    /// The first of the pack's servers that is installed; the first one when none is (its status then says not found).
    var server: (cmd: String, args: [String])? {
        let s = pack.servers.first { LSPHub.shared.find($0.cmd) != nil } ?? pack.servers.first
        return s.map { ($0.cmd, $0.args) }
    }
}

/// Servers the user picked by hand (Settings > Language Servers > Choose…): command -> absolute path. Per user, not per project.
enum ServerPaths {
    static let key = "serverPaths"
    static func get(_ cmd: String) -> String? { (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[cmd] }
    static func set(_ cmd: String, _ path: String?) {
        var d = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
        d[cmd] = path
        UserDefaults.standard.set(d, forKey: key)
    }
    /// Why this file can't be used as a server, or nil when it can: an absolute path to an executable regular file, outside the project
    /// (a file inside it could come from the repo and would run before you trust anything).
    static func problem(_ path: String, root: URL?) -> String? { problem(path, roots: root.map { [$0] } ?? []) }
    static func problem(_ path: String, roots: [URL]) -> String? {
        guard path.hasPrefix("/") else { return "Use a full path." }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: real, isDirectory: &isDir), !isDir.boolValue,
              FileManager.default.isExecutableFile(atPath: real) else { return "\((path as NSString).lastPathComponent) is not a program you can run." }
        if roots.contains(where: { pathInside(real, root: $0.resolvingSymlinksInPath().path) }) { return "Pick a server outside the open folders." }
        return nil
    }
}

/// A language server the user added in ~/.config/lide/servers.json: for file types lide has no pack for, or to replace a built-in one.
struct UserServer: Decodable, Equatable {
    let name: String?
    let extensions: [String]
    let command: String
    let args: [String]?
    let languageId: String
    let lineComment: String?
}

enum UserServers {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/lide/servers.json")
    static var list: [UserServer] = []
    private(set) static var error: String? // why the file was not used, for Settings
    private static var loaded: Data?

    static func forExtension(_ ext: String) -> UserServer? {
        let e = ext.lowercased()
        return list.first { $0.extensions.contains { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) == e } }
    }

    /// Read the file again; true when what it says changed. A broken file uses no user servers until it is fixed.
    @discardableResult
    static func load() -> Bool {
        let data = try? Data(contentsOf: url)
        guard data != loaded else { return false }
        loaded = data
        let old = list
        (list, error) = data.map(parse) ?? ([], nil)
        if let error { FileHandle.standardError.write("lide: \(url.path): \(error)\n".data(using: .utf8)!) }
        return list != old
    }

    static func parse(_ data: Data) -> ([UserServer], String?) {
        do { return (try JSONDecoder().decode([UserServer].self, from: data), nil) } catch let e as DecodingError {
            func at(_ c: DecodingError.Context) -> String { c.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined() }
            let why: String = switch e {
            case .keyNotFound(let k, let c): "entry \(at(c)) has no \"\(k.stringValue)\""
            case .typeMismatch(_, let c), .valueNotFound(_, let c): c.codingPath.isEmpty ? "the file must be a list of servers" : "wrong type at \(at(c))"
            case .dataCorrupted(let c): c.codingPath.isEmpty ? "not valid JSON, or not a list of servers" : "bad value at \(at(c))"
            @unknown default: "can't read it"
            }
            return ([], why)
        } catch { return ([], "can't read it") }
    }

    static let example = """
    [
      {
        "name": "Protobuf",
        "extensions": ["proto"],
        "command": "buf",
        "args": ["lsp", "serve"],
        "languageId": "proto",
        "lineComment": "//"
      }
    ]

    """
}

extension Doc {
    /// The user's server for this file's extension, unless the language was changed from the status bar.
    var userServer: UserServer? { lang == Lang(url) ? UserServers.forExtension(url.pathExtension) : nil }
    var server: (cmd: String, args: [String])? { userServer.map { ($0.command, $0.args ?? []) } ?? lang?.server }
    var lspId: String? { userServer?.languageId ?? lang?.lspId }
    var lineComment: String? { userServer?.lineComment ?? lang?.pack.lineComment }
    var langName: String { lang.map(languageName) ?? userServer?.name ?? "Plain Text" }
}

extension Pal {
    /// Color for a capture or token name, walking "a.b.c" -> "a.b" -> "a". nil when the theme has nothing for it.
    func known(_ capture: String) -> NSColor? {
        var k = Substring(capture)
        while true {
            if let c = syntax[String(k)] { return c }
            guard let i = k.lastIndex(of: ".") else { return nil }
            k = k[..<i]
        }
    }
}

/// LSP semantic token types that add something tree-sitter cannot know (type vs variable, method vs function).
/// The others (keyword, string, comment, number, variable) are left to tree-sitter.
func captureForToken(_ t: String) -> String? {
    switch t {
    case "type", "class", "interface", "struct", "enum", "typeParameter", "namespace": "type"
    case "function", "macro", "decorator": "function"
    case "method": "function.method"
    case "enumMember": "constant"
    case "parameter": "variable.parameter"
    case "property": "property"
    default: nil
    }
}

/// Tree-sitter state of one Doc. The first parse runs off the main thread on an immutable copy; edits and highlights run on main.
final class SyntaxState {
    var ts: TSDoc? // nil until the first parse is done
    var parsing = false
    var quick: TSDoc? // throwaway parse of the text up to the first screen, until the full parse lands
    var repaint: [NSRange] = [] // changed since the last paint, new coordinates
    var gen = 0 // bumped when the language changes: a parse started before is thrown away

    func reset() { ts = nil; quick = nil; repaint = []; parsing = false; gen += 1 }
}

extension Doc {
    var hasGrammar: Bool { lang?.pack.ts != nil && !large }

    /// Big file, first chunk showing: parse only the text up to the end of the first screen so it has colors at once.
    /// Not used for edits: the full parse replaces it.
    func quickSyntax() {
        guard let tl = lang?.pack.ts, !large, syntax.ts == nil, syntax.quick == nil else { return }
        let w = paintWindow(margin: 0)
        let ns = self.ns
        guard NSMaxRange(w) <= 100_000, NSMaxRange(w) < ns.length else { return }
        let cut = ns.lineRange(for: NSRange(location: NSMaxRange(w), length: 0)).upperBound
        syntax.quick = TSDoc(tl, text: ns.substring(with: NSRange(location: 0, length: cut)) as NSString)
    }

    /// Parse the whole text off main, then call done on main. If the text changed meanwhile, parse again.
    func startSyntax(done: @escaping () -> Void) {
        guard let tl = lang?.pack.ts, !large, !syntax.parsing, syntax.ts == nil else { return }
        syntax.parsing = true
        let t0 = Date()
        let snap = ns.copy() as! NSString
        trace("  syntax snapshot copy", since: t0)
        let mark = edits, gen = syntax.gen
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let t = TSDoc(tl, text: snap)
            DispatchQueue.main.async {
                let t1 = Date()
                defer { trace("  syntax hand-off on main", since: t1) }
                guard let self, !self.cancelled, gen == self.syntax.gen else { return }
                self.syntax.parsing = false
                if self.edits != mark { self.startSyntax(done: done); return }
                self.syntax.ts = t
                self.syntax.quick = nil
                done()
            }
        }
    }

    /// From didProcessEditing: range is the edited range in the new text.
    func syntaxEdited(_ range: NSRange, delta: Int) {
        guard let t = syntax.ts else { syntax.quick = nil; return } // an early edit makes the prefix tree stale: plain text until the full parse
        let old = NSRange(location: range.location, length: range.length - delta)
        syntax.repaint += t.edit(range: old, newLength: range.length, text: ns)
        syntax.repaint.append(range)
    }

    /// Ranges to repaint: what changed, snapped to lines, inside the viewport. Anything changed outside it forgets the painted window.
    func takeRepaint() -> [NSRange] {
        let ns = self.ns, view = visibleChars
        let seen = NSRange(location: max(0, view.location - 2000), length: view.length + 4000)
        var out: [NSRange] = []
        for r in syntax.repaint.sorted(by: { $0.location < $1.location }) {
            let r = NSIntersectionRange(NSRange(location: 0, length: ns.length), r)
            let lines = ns.lineRange(for: r)
            let inside = NSIntersectionRange(lines, seen)
            if inside.length == 0 && lines.length > 0 { painted = NSRange(location: 0, length: 0); continue }
            if let last = out.last, NSMaxRange(last) >= inside.location { out[out.count - 1] = NSUnionRange(last, inside) } else { out.append(inside) }
        }
        syntax.repaint = []
        return out
    }
}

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
    editorUISelfTest()
    print("syntax selftest ok")
}
