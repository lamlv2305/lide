import Foundation

/// Settings a language server gets (initializationOptions, and the answer to workspace/configuration), one JSON file per language:
/// ~/.config/lide/lsp/go.json, swift.json, typescript.json… Defaults ship below; the files change them with no rebuild.
/// A file's keys win over the defaults one level deep: an "analyses" there replaces the whole default "analyses".
enum ServerSettings {
    static var dir = UserServers.url.deletingLastPathComponent().appendingPathComponent("lsp") // tests change it
    static var user: [String: [String: Any]] = [:] // by file name (go, typescript…); tests set it
    private(set) static var errors: [String: String] = [:] // file name -> why it is not used, for Settings
    private static var loaded: [String: Data] = [:]

    /// Built-in settings by file name; also what a missing file starts with when opened from Settings.
    static let defaults: [String: String] = [
        // staticcheck's own default set: all checks but these style ones (unset, gopls runs a smaller subset)
        "go": """
        {
          "staticcheck": true,
          "hints": { "parameterNames": true, "assignVariableTypes": true, "rangeVariableTypes": true, "functionTypeParameters": true, "constantValues": true },
          "analyses": { "ST1000": false, "ST1003": false, "ST1016": false, "ST1020": false, "ST1021": false, "ST1022": false }
        }

        """,
    ]
    private static let builtIn = defaults.compactMapValues { parse(Data($0.utf8)).0 }

    /// The files a server reads: one per language it serves (typescript-language-server: typescript.json).
    /// ponytail: servers from servers.json get none; add a "settings" name there if someone needs it.
    static func names(_ cmd: String) -> [String] {
        var out: [String] = []
        for l in LanguagePack.allServers.first(where: { $0.spec.cmd == cmd })?.langs ?? [] where !out.contains(l.settingsName) { out.append(l.settingsName) }
        return out
    }

    static func `for`(_ cmd: String) -> [String: Any] {
        let n = names(cmd)
        return (n.compactMap { builtIn[$0] } + n.compactMap { user[$0] }).reduce(into: [:]) { all, s in all.merge(s) { _, new in new } }
    }

    static func url(_ name: String) -> URL { dir.appendingPathComponent(name + ".json") }

    /// Read the folder again; true when what it says changed. A broken file is not used (defaults only) until it is fixed.
    @discardableResult
    static func load() -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var data: [String: Data] = [:]
        for f in files where f.pathExtension == "json" { data[f.deletingPathExtension().lastPathComponent] = try? Data(contentsOf: f) }
        guard data != loaded else { return false }
        loaded = data
        let old = user
        user = [:]
        errors = [:]
        for (name, d) in data {
            let (s, why) = parse(d)
            user[name] = s
            errors[name] = why
            if let why { FileHandle.standardError.write("lide: \(url(name).path): \(why)\n".data(using: .utf8)!) }
        }
        return !NSDictionary(dictionary: user).isEqual(to: old)
    }

    static func parse(_ data: Data) -> ([String: Any]?, String?) {
        guard let o = try? JSONSerialization.jsonObject(with: data) else { return (nil, "not valid JSON") }
        guard let s = o as? [String: Any] else { return (nil, "must be an object of settings") }
        return (s, nil)
    }
}

extension Lang {
    /// Its settings file in ~/.config/lide/lsp: one per server family, so JS and TS share typescript.json, C and C++ c.json.
    var settingsName: String {
        switch self {
        case .js, .jsx, .ts, .tsx: "typescript"
        case .c, .cpp: "c"
        default: "\(self)"
        }
    }
}
