import AppKit

/// One rg match, with the column and length already in UTF-16 (NSString) units.
struct Hit: Equatable {
    let path: String // relative to the root
    let line: Int // 1-based
    let col: Int
    let len: Int
    let text: String
}

/// For finding and running tools: keep absolute entries only, drop folders inside the project (a repo must not
/// plant its own "rg" or "gopls"), drop repeats. Whole path components are compared, after symlinks.
func sanitizePath(_ dirs: [String], root: URL?) -> [String] { sanitizePath(dirs, roots: root.map { [$0] } ?? []) }

/// Same, dropping folders inside any of the open folders.
func sanitizePath(_ dirs: [String], roots: [URL]) -> [String] {
    let rootPaths = roots.map { $0.resolvingSymlinksInPath().path }
    var seen = Set<String>()
    return dirs.compactMap { d in
        guard d.hasPrefix("/") else { return nil }
        let real = URL(fileURLWithPath: d).resolvingSymlinksInPath().path
        if rootPaths.contains(where: { pathInside(real, root: $0) }) { return nil }
        let clean = URL(fileURLWithPath: d).standardizedFileURL.path
        return seen.insert(clean).inserted ? clean : nil
    }
}

/// The open folders as search and go-to-file see them. One folder: paths relative to it (as before).
/// Several: each path starts with its folder's name, made unique ("app", "app (2)").
struct Folders: Equatable {
    let urls: [URL]
    let labels: [String]
    init(_ urls: [URL]) {
        self.urls = urls
        var used = Set<String>(), out: [String] = []
        for u in urls { // unique against every label so far, also a folder really named "app (2)"
            let n = u.lastPathComponent
            var l = n, k = 1
            while used.contains(l) { k += 1; l = "\(n) (\(k))" }
            used.insert(l)
            out.append(l)
        }
        labels = out
    }
    var key: String { urls.map(\.path).joined(separator: "\n") }
    // ponytail: a folder opened inside another open folder lists its files twice in search and go to file; dedupe if people nest folders
    var paths: [String] { urls.map(\.path) }

    /// The path shown for a file: relative to its folder (the deepest one), with that folder's name first when there are several.
    func rel(_ abs: String) -> String {
        let inside = urls.indices.filter { abs.hasPrefix(urls[$0].path + "/") }
        guard let i = inside.max(by: { urls[$0].path.count < urls[$1].path.count }) else { return abs }
        let r = String(abs.dropFirst(urls[i].path.count + 1))
        return urls.count == 1 ? r : labels[i] + "/" + r
    }

    /// Back from a shown path to the file.
    func url(_ rel: String) -> URL? {
        if rel.hasPrefix("/") { return URL(fileURLWithPath: rel) }
        guard let first = urls.first else { return nil }
        if urls.count == 1 { return first.appendingPathComponent(rel) }
        for (i, l) in labels.enumerated() where rel.hasPrefix(l + "/") { return urls[i].appendingPathComponent(String(rel.dropFirst(l.count + 1))) }
        return nil
    }
}

/// Search is ripgrep (rg on PATH): it is fast and already skips .gitignore'd files.
enum Ripgrep {
    static var dirs: [String] = sanitizePath((ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        + ["/opt/homebrew/bin", "/usr/local/bin"], root: nil)
    static var exe: String? { dirs.lazy.map { $0 + "/rg" }.first(where: FileManager.default.isExecutableFile) }

    /// The query is passed with -e so one starting with "-" is never read as a flag.
    static func textArgs(_ query: String, root: String) -> [String] { textArgs(query, roots: [root]) }
    static func textArgs(_ query: String, roots: [String]) -> [String] {
        ["--json", "--no-config", "--no-require-git", "--fixed-strings", "--smart-case", "--max-filesize", "4M", "-e", query, "--"] + roots
    }
    static func fileArgs(roots: [String]) -> [String] { ["--files", "--no-config", "--no-require-git", "--hidden", "-g", "!.git/", "--"] + roots }

    /// One line of "rg --json" output; nil for anything but a text match.
    static func parse(_ line: Data, root: String) -> Hit? {
        parse(line) { $0.hasPrefix(root + "/") ? String($0.dropFirst(root.count + 1)) : $0 }
    }
    static func parse(_ line: Data, rel: (String) -> String) -> Hit? {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], o["type"] as? String == "match",
              let d = o["data"] as? [String: Any],
              let path = (d["path"] as? [String: Any])?["text"] as? String, // binary names come as "bytes": skip
              let text = (d["lines"] as? [String: Any])?["text"] as? String,
              let n = d["line_number"] as? Int,
              let m = (d["submatches"] as? [[String: Any]])?.first,
              let start = m["start"] as? Int, let end = m["end"] as? Int
        else { return nil }
        let col = utf16(text, bytes: start)
        return Hit(path: rel(path), line: n, col: col, len: utf16(text, bytes: end) - col, text: text)
    }

    /// rg gives byte offsets; NSString wants UTF-16 offsets.
    static func utf16(_ s: String, bytes: Int) -> Int {
        String(decoding: s.utf8.prefix(bytes), as: UTF8.self).utf16.count
    }

    /// File name match: name contains query beats path contains query beats letters in order.
    static func rank(_ files: [String], _ query: String, limit: Int = 200) -> [String] {
        let q = query.lowercased()
        if q.isEmpty { return Array(files.prefix(limit)) }
        var scored: [(Int, String)] = []
        for f in files {
            let p = f.lowercased()
            let name = p.split(separator: "/").last.map(String.init) ?? p
            let s: Int
            if name.hasPrefix(q) { s = 0 } else if name.contains(q) { s = 1000 } else if p.contains(q) { s = 2000 }
            else if inOrder(q, p) { s = 3000 } else { continue }
            scored.append((s + p.count, f))
        }
        return scored.sorted { $0.0 < $1.0 }.prefix(limit).map(\.1)
    }

    private static func inOrder(_ q: String, _ p: String) -> Bool {
        var i = q.startIndex
        for c in p where i < q.endIndex && c == q[i] { i = q.index(after: i) }
        return i == q.endIndex
    }
}

/// Splits a byte stream into lines. A chunk may end mid-line or mid-UTF-8 character: 0x0A never occurs inside
/// a multi-byte character, so cutting on it is safe and the partial tail waits for the next chunk.
struct LineSplitter {
    private var buf = Data()
    mutating func feed(_ chunk: Data) -> [Data] {
        buf.append(chunk)
        guard let last = buf.lastIndex(of: 10) else { return [] }
        let lines = buf[..<last].split(separator: 10).map { Data($0) }
        buf = Data(buf[(last + 1)...])
        return lines
    }
    /// What is left at EOF (a last line without a newline).
    mutating func finish() -> [Data] { defer { buf = Data() }; return buf.isEmpty ? [] : [buf] }
}

/// Runs a process (rg) and streams its output lines: split and parsed on the reader thread, delivered to main in
/// batches at most every ~16 ms. cancel() kills it and drops everything still in flight.
final class RgRun {
    private var stop: (() -> Void)?

    private final class Session<T> {
        let lock = NSLock()
        var items: [T] = []
        var scheduled = false, dead = false
    }

    /// onBatch returns false when it has enough. exe is for tests; nil means rg.
    func start<T>(_ args: [String], exe: String? = nil, parse: @escaping (Data) -> T?, onBatch: @escaping ([T]) -> Bool, onEnd: @escaping (String?) -> Void) {
        cancel()
        guard let exe = exe ?? Ripgrep.exe else { onEnd("rg not found: brew install ripgrep"); return }
        let p = Process(), out = Pipe(), s = Session<T>()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice // else rg may read stdin
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Ripgrep.dirs.joined(separator: ":")
        p.environment = env
        var split = LineSplitter() // only touched by the reader callback, which is serial
        let flush: () -> Void = { [weak self] in // main
            s.lock.lock(); let items = s.items; s.items = []; s.scheduled = false; let dead = s.dead; s.lock.unlock()
            guard !dead, !items.isEmpty else { return }
            if !onBatch(items) { self?.cancel(); onEnd(nil) }
        }
        out.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            let isEOF = chunk.isEmpty
            if isEOF { h.readabilityHandler = nil }
            let parsed = (isEOF ? split.finish() : split.feed(chunk)).compactMap(parse)
            s.lock.lock()
            s.items += parsed
            let schedule = !isEOF && !parsed.isEmpty && !s.scheduled && !s.dead
            if schedule { s.scheduled = true }
            s.lock.unlock()
            if schedule { DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: flush) }
            if isEOF {
                DispatchQueue.main.async {
                    flush()
                    s.lock.lock(); let dead = s.dead; s.lock.unlock()
                    if !dead { onEnd(nil) }
                }
            }
        }
        stop = {
            s.lock.lock(); s.dead = true; s.items = []; s.lock.unlock()
            out.fileHandleForReading.readabilityHandler = nil
            if p.isRunning { p.terminate() }
        }
        do { try p.run() } catch { stop = nil; onEnd("can't run rg") }
    }

    func cancel() { stop?(); stop = nil }
}
