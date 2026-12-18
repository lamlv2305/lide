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
    let ts: TSLang? // nil: no grammar, regex colors in Highlight.swift (md; C and C++, whose macro-heavy code reparses at full-parse cost, ~10 ms a keystroke)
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
        LanguagePack(lang: .json, extensions: ["json", "jsonc"], lspId: "json", servers: [], ts: .json, lineComment: nil, indent: 2),
        LanguagePack(lang: .yaml, extensions: ["yaml", "yml"], lspId: "yaml", servers: [.yamlls], ts: .yaml, lineComment: "#", indent: 2),
        LanguagePack(lang: .swift, extensions: ["swift"], lspId: "swift", servers: [.sourcekit], ts: .swift, lineComment: "//", indent: nil),
        LanguagePack(lang: .c, extensions: ["c", "h"], lspId: "c", servers: [.clangd], ts: nil, lineComment: "//", indent: nil),
        LanguagePack(lang: .cpp, extensions: ["cc", "cpp", "cxx", "hh", "hpp", "hxx"], lspId: "cpp", servers: [.clangd], ts: nil, lineComment: "//", indent: nil),
        LanguagePack(lang: .python, extensions: ["py", "pyi"], lspId: "python", servers: [.basedpyright, .pyright, .pylsp], ts: .python, lineComment: "#", indent: 4),
        LanguagePack(lang: .solidity, extensions: ["sol"], lspId: "solidity", servers: [.solidity], ts: .solidity, lineComment: "//", indent: 4),
        LanguagePack(lang: .java, extensions: ["java"], lspId: "java", servers: [.jdtls], ts: .java, lineComment: "//", indent: 4),
        LanguagePack(lang: .lua, extensions: ["lua"], lspId: "lua", servers: [.luals], ts: .lua, lineComment: "--", indent: nil),
        LanguagePack(lang: .ruby, extensions: ["rb", "rake", "gemspec"], lspId: "ruby", servers: [.rubyLsp], ts: .ruby, lineComment: "#", indent: 2),
        LanguagePack(lang: .zig, extensions: ["zig"], lspId: "zig", servers: [.zls], ts: .zig, lineComment: "//", indent: 4),
        LanguagePack(lang: .bash, extensions: ["sh", "bash"], lspId: "shellscript", servers: [.bashls], ts: .bash, lineComment: "#", indent: nil),
        LanguagePack(lang: .diff, extensions: ["diff", "patch"], lspId: "diff", servers: [], ts: nil, lineComment: nil, indent: nil),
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
    case go, rust, js, jsx, ts, tsx, md, json, yaml, swift, c, cpp, python, solidity, java, lua, ruby, zig, bash, diff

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
