import AppKit

/// Inline blame (parse, age, a real git run on unsaved text) and Show Changes.
func gitFeaturesSelfTest(_ area: EditorArea, _ dir: URL) {
    func spin(_ s: Double, _ done: () -> Bool) { let end = Date() + s; while !done() && Date() < end { RunLoop.main.run(until: Date() + 0.01) } }
    let porcelain = "1234567890123456789012345678901234567890 3 3 1\nauthor Ada\nauthor-mail <a@x>\nauthor-time 1000\nsummary Fix it\nfilename a.go\n\tcode\n"
    let b = GitBlame.parse(porcelain)
    precondition(b?.author == "Ada" && b?.summary == "Fix it" && b?.committed == true, "blame parse: \(String(describing: b))")
    precondition(b?.label(now: Date(timeIntervalSince1970: 1000 + 3 * 86400)) == "Ada, 3 days ago · Fix it", "blame label")
    precondition(GitBlame.parse("0000000000000000000000000000000000000000 1 1 1\nauthor Not Committed Yet\n")?.label() == "Not committed yet", "uncommitted")
    precondition(GitBlame.ago(Date(timeIntervalSince1970: 0), now: Date(timeIntervalSince1970: 3600)) == "1 hour ago", "ago")

    let d0 = GitBlame.diff(name: "x.go", old: "a\nb\nc\n", new: "a\nB\nc\n")
    precondition(d0?.contains("-b\n+B") == true && d0?.contains("--- a/x.go") == true, "diff: \(String(describing: d0))")
    precondition(GitBlame.diff(name: "x.go", old: "same\n", new: "same\n") == "", "no changes, empty diff")

    // a real repo: the committed line names its author, an edited one is not committed yet
    let repo = dir.appendingPathComponent("repo")
    try? FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    let f = repo.appendingPathComponent("r.go")
    try? "package r\n\nvar x = 1\n".write(to: f, atomically: true, encoding: .utf8)
    let sh = Process()
    sh.executableURL = URL(fileURLWithPath: "/bin/sh")
    sh.arguments = ["-c", "cd \"$0\" && git init -q && git add r.go && git -c user.name=Tester -c user.email=t@x commit -qm 'first commit'", repo.path]
    try? sh.run(); sh.waitUntilExit()
    LSPHub.trustForThisRun(repo)
    if sh.terminationStatus == 0 {
        let c = GitBlame.line(f, line: 2, text: "package r\n\nvar x = 1\n")
        precondition(c?.author == "Tester" && c?.summary == "first commit", "real blame: \(String(describing: c))")
        precondition(GitBlame.line(f, line: 2, text: "package r\n\nvar x = 2\n")?.committed == false, "unsaved edit: not committed yet")
    } else { print("git blame: SKIPPED (no git)") }

    // Show Changes opens a read-only diff tab with colors; a second time replaces it
    guard let cur = area.current else { return }
    cur.baseLines = ["package a", "", "func Old() {}", ""]
    area.showChanges()
    spin(5) { area.current?.lang == .diff }
    let tab = area.current!
    precondition(tab.lang == .diff && tab.readOnlyReason != nil && (tab.ns as String).contains("+func A() {}"), "changes tab: \(tab.ns)")
    area.show(cur)
    area.showChanges()
    spin(5) { area.current?.lang == .diff && area.current !== tab }
    precondition(area.docs.filter { $0.lang == .diff }.count == 1, "one changes tab per file")
}
