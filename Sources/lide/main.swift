import AppKit

signal(SIGPIPE, SIG_IGN) // a dead language server must not kill the editor

let args = CommandLine.arguments
let tracing = args.contains("--trace")
let traceStart = processStartTime()
/// lide --trace: print ms since process start for each step.
func trace(_ label: String, since: Date? = nil) {
    guard tracing else { return }
    let ms = since.map { Date().timeIntervalSince($0) * 1000 } ?? Date().timeIntervalSince(traceStart) * 1000
    FileHandle.standardError.write(String(format: "trace %8.1f ms  %@\n", ms, label).data(using: .utf8)!)
}

if args.contains("--selftest") { keepingSettings(selfTest); exit(0) }
if args.contains("--selftest-syntax") { keepingSettings { treeSitterSelfTest(); smartIndentSelfTest() }; exit(0) } // grammars, queries, Enter indent
if let i = args.firstIndex(of: "--lsp-check"), i + 1 < args.count { lspCheck(args[i + 1]) }
if let i = args.firstIndex(of: "--bench-open"), i + 1 < args.count {
    Bench.open(args[i + 1], png: args.firstIndex(of: "--png").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil })
}
if let i = args.firstIndex(of: "--bench-edit"), i + 1 < args.count { Bench.edit(args[i + 1]) }
if args.contains("--bench-diff") { Bench.diff() }
if let i = args.firstIndex(of: "--bench-enter"), i + 1 < args.count { Bench.enter(args[i + 1]) }
if let i = args.firstIndex(of: "--bench-json") { Bench.json(Array(args[(i + 1)...])) }
if let i = args.firstIndex(of: "--bench-parse"), i + 1 < args.count { Bench.parse(args[i + 1]) }
if let i = args.firstIndex(of: "--ui-check"), i + 1 < args.count { exit(runUICheck(path: args[i + 1])) }
if args.contains("--render") { renderMain(args: args) }

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.regular)
app.run()

/// Tests flip settings and put them back, but a failed run stops before that: the next run puts back this snapshot first.
/// Only settings keys: recent folders and sessions belong to the user's own runs.
func keepingSettings(_ body: () -> Void) {
    let keys = ["autoClosePairs", "detectIndentation", "serverPaths", "fontName", "fontSize", "formatOnSave", "iconTheme", "indentGuides", "inlayHints", "inlineBlame",
                "insertFinalNewline", "insertSpaces", "lineHeight", "tabSize", "themeDark", "themeLight", "trimTrailingWhitespace", "wordWrap", "lastRoot"]
    let d = UserDefaults.standard
    let snap = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lide-selftest-settings.plist")
    func restore(_ saved: [String: Any]) { for k in keys { if let v = saved[k] { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } } }
    if let saved = NSDictionary(contentsOf: snap) as? [String: Any] { restore(saved) } // the last run crashed
    else { NSDictionary(dictionary: Dictionary(uniqueKeysWithValues: keys.compactMap { k in d.object(forKey: k).map { (k, $0) } })).write(to: snap, atomically: true) }
    body()
    restore(NSDictionary(contentsOf: snap) as? [String: Any] ?? [:])
    try? FileManager.default.removeItem(at: snap)
}

func processStartTime() -> Date {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    sysctl(&mib, 4, &info, &size, nil, 0)
    let tv = info.kp_proc.p_un.__p_starttime
    return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
}

var alertSink: ((String) -> Void)? // tests collect messages here instead of showing a dialog
func alert(_ text: String) {
    if let alertSink { alertSink(text); return }
    let a = NSAlert()
    a.messageText = text
    a.runModal()
}
