import Foundation

/// Who last changed a line, from "git blame --porcelain" run on the text in the editor (unsaved edits count).
struct BlameLine: Equatable {
    let author: String
    let time: Date?
    let summary: String
    let committed: Bool

    /// "Ada, 3 days ago · Fix the parser", or "Not committed yet".
    func label(now: Date = Date()) -> String {
        guard committed else { return "Not committed yet" }
        return [author, time.map { GitBlame.ago($0, now: now) }].compactMap { $0 }.joined(separator: ", ") + (summary.isEmpty ? "" : " · " + summary)
    }
}

enum GitBlame {
    /// Line is 0-based. Blocking: call off main. nil: not in git, not trusted, a repo filter, or git failed.
    static func line(_ url: URL, line: Int, text: String) -> BlameLine? {
        let dir = url.deletingLastPathComponent()
        guard LSPHub.isTrusted(url), !GitStatus.definesFilter(in: dir) else { return nil }
        let p = Process(), out = Pipe(), inp = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-c", "core.fsmonitor=false", "-C", dir.path, "blame", "--no-textconv", "--porcelain", "-L", "\(line + 1),\(line + 1)",
                       "--contents", "-", "--", "./" + url.lastPathComponent]
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"
        p.environment = env
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = inp
        guard (try? p.run()) != nil else { return nil }
        DispatchQueue.global(qos: .utility).async { // write while reading: a pipe holds only 64 KB
            try? inp.fileHandleForWriting.write(contentsOf: Data(text.utf8))
            try? inp.fileHandleForWriting.close()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? parse(String(decoding: data, as: UTF8.self)) : nil
    }

    static func parse(_ s: String) -> BlameLine? {
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false)
        guard let head = lines.first, let sha = head.split(separator: " ").first, sha.count >= 40 else { return nil }
        var author = "", time: Date?, summary = ""
        for l in lines.dropFirst() {
            if l.hasPrefix("\t") { break } // the line's own text ends the headers
            if l.hasPrefix("author ") { author = String(l.dropFirst(7)) }
            else if l.hasPrefix("author-time "), let t = Double(l.dropFirst(12)) { time = Date(timeIntervalSince1970: t) }
            else if l.hasPrefix("summary ") { summary = String(l.dropFirst(8)) }
        }
        return BlameLine(author: author, time: time, summary: summary, committed: !sha.allSatisfy { $0 == "0" })
    }

    static func ago(_ d: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(d)))
        let (n, unit): (Int, String) = s < 60 ? (0, "") : s < 3600 ? (s / 60, "minute") : s < 86400 ? (s / 3600, "hour")
            : s < 86400 * 30 ? (s / 86400, "day") : s < 86400 * 365 ? (s / (86400 * 30), "month") : (s / (86400 * 365), "year")
        return n == 0 ? "just now" : "\(n) \(unit)\(n == 1 ? "" : "s") ago"
    }

    /// Unified diff of git's staged copy against the editor text, with git diff --no-index on two temporary files.
    /// "" when they are the same; nil when git failed. Blocking: call off main.
    static func diff(name: String, old: String, new: String) -> String? {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("lide-diff-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        for (side, text) in [("a", old), ("b", new)] {
            let d = tmp.appendingPathComponent(side)
            guard (try? fm.createDirectory(at: d, withIntermediateDirectories: true)) != nil,
                  (try? text.write(to: d.appendingPathComponent(name), atomically: false, encoding: .utf8)) != nil else { return nil }
        }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.currentDirectoryURL = tmp
        p.arguments = ["diff", "--no-index", "--no-ext-diff", "--no-textconv", "--no-color", "--no-prefix", "-U3", "--", "a/" + name, "b/" + name]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus <= 1 else { return nil } // 1: they differ
        return String(decoding: data, as: UTF8.self)
    }
}
