import AppKit

// Home screen: shown when lide starts with nothing to open. Start, Recent and Shortcuts, all drawn in the theme colors.

enum Launch: Equatable { case open([URL]), reopen(URL), home }

/// Files or folders given: open them. Else the last folder if it is still there. Else the home screen.
func decideLaunch(urls: [URL], lastRoot: String?, exists: (String) -> Bool) -> Launch {
    if !urls.isEmpty { return .open(urls) }
    if let last = lastRoot, exists(last) { return .reopen(URL(fileURLWithPath: last)) }
    return .home
}

struct HomeItem {
    var title: String
    var detail = ""   // muted, after the title
    var hint = ""     // muted, right-aligned (key hint)
    var action: (() -> Void)? // nil: a row that only shows text
}

/// One line of the home screen. Clickable rows get a hover tint; `filled` ones look like buttons.
final class HomeRow: StyledView {
    let item: HomeItem
    let filled: Bool
    private var hovering = false

    init(_ item: HomeItem, filled: Bool) {
        self.item = item
        self.filled = filled
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirty: NSRect) {
        let p = pal, r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        if filled { (hovering ? p.hover : p.panel).setFill(); shape.fill(); p.border.setFill(); p.border.setStroke(); shape.lineWidth = 1; shape.stroke() }
        else if hovering { p.hover.setFill(); shape.fill() }
        let mid = bounds.midY
        var x = r.minX + Style.s12, right = r.maxX - Style.s12
        if !item.hint.isEmpty { right -= Style.text(item.hint, x: right, midY: mid, font: Style.uiSmall, color: hovering ? p.text : p.muted, right: true) + Style.s12 }
        let tw = Style.text(item.title, x: x, midY: mid, font: Style.ui, color: p.text, maxW: max(right - x, 0))
        x += tw + Style.s8
        if !item.detail.isEmpty, right - x > 20 { Style.text(item.detail, x: x, midY: mid, font: Style.uiSmall, color: hovering ? p.text : p.muted, maxW: right - x) }
    }
    override func mouseDown(with e: NSEvent) { item.action?() }
    override func mouseEntered(with e: NSEvent) { if item.action != nil { hovering = true; needsDisplay = true } }
    override func mouseExited(with e: NSEvent) { hovering = false; needsDisplay = true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
}

final class HomeView: StyledView {
    static let maxRecent = 8
    var start: [HomeItem] = [] { didSet { rebuild() } }
    var recent: [HomeItem] = [] { didSet { rebuild() } }
    var shortcuts: [HomeItem] = [] { didSet { rebuild() } }
    /// Title and key hint of every action row, for tests.
    var labels: [(String, String)] { (start + shortcuts).map { ($0.title, $0.hint) } }
    private var rows: [HomeRow] = []
    private(set) var headers: [(String, CGFloat)] = []
    private var titleY: CGFloat = 0

    private func rebuild() {
        rows.forEach { $0.removeFromSuperview() }
        rows = start.map { HomeRow($0, filled: true) } + recent.map { HomeRow($0, filled: false) } + shortcuts.map { HomeRow($0, filled: false) }
        rows.forEach(addSubview)
        needsLayout = true; needsDisplay = true
    }

    override func layout() {
        super.layout()
        let colW = min(520, bounds.width - 48), x = ((bounds.width - colW) / 2).rounded()
        let startH: CGFloat = 36, rowH: CGFloat = 28
        func block(_ n: Int, _ h: CGFloat, _ gap: CGFloat) -> CGFloat { 26 + CGFloat(max(n, 1)) * (h + gap) + 12 }
        let total = 56 + block(start.count, startH, 6) + (recent.isEmpty ? 0 : block(recent.count, rowH, 0)) + block(shortcuts.count, rowH, 0)
        var y = max(24, ((bounds.height - total) / 3).rounded())
        titleY = y + 20; y += 56
        headers = []
        var i = 0
        func section(_ name: String, _ n: Int, _ h: CGFloat, _ gap: CGFloat) {
            headers.append((name, y + 10)); y += 26
            for _ in 0..<n { rows[i].frame = NSRect(x: x, y: y, width: colW, height: h); i += 1; y += h + gap }
            if n == 0 { y += h }
            y += 12
        }
        section("Start", start.count, startH, 6)
        if !recent.isEmpty { section("Recent", recent.count, rowH, 0) } // hidden when empty
        section("Shortcuts", shortcuts.count, rowH, 0)
    }

    override func draw(_ dirty: NSRect) {
        let p = pal
        p.bg.setFill(); bounds.fill()
        let colW = min(520, bounds.width - 48), x = ((bounds.width - colW) / 2).rounded()
        Style.text("lide", x: x, midY: titleY, font: .systemFont(ofSize: 30, weight: .semibold), color: p.text)
        for (name, midY) in headers { Style.text(name, x: x + Style.s12, midY: midY, font: .systemFont(ofSize: 12, weight: .semibold), color: p.muted) }
    }
}

extension NSMenu {
    /// The item with this action, searching submenus.
    func item(for action: Selector) -> NSMenuItem? {
        for i in items {
            if i.action == action { return i }
            if let found = i.submenu?.item(for: action) { return found }
        }
        return nil
    }
}

extension AppDelegate {
    static let homeStart: [Selector] = [#selector(openFolder(_:)), #selector(openFile(_:))]
    static let homeShortcuts: [Selector] = [#selector(goToFile(_:)), #selector(commandPalette(_:)), #selector(findInFiles(_:)), #selector(showSettings(_:))]

    /// What to do at launch: open what was given, reopen the last folder, or show the home screen.
    func applyLaunch(_ urls: [URL]) {
        switch decideLaunch(urls: urls, lastRoot: UserDefaults.standard.string(forKey: "lastRoot"), exists: { FileManager.default.fileExists(atPath: $0) }) {
        case .open(let u): open(u)
        case .reopen(let u): openRoot(u)
        case .home: showHome()
        }
    }

    var homeShown: Bool { !rootView.home.isHidden }

    func showHome() {
        buildHome()
        window.title = "lide"
        rootView.titleBar.project = "lide"
        rootView.setHome(true)
    }

    func hideHome() {
        guard homeShown else { return }
        rootView.setHome(false)
        rootView.titleBar.project = ""
    }

    /// Rows go stale when a recent folder is dropped or cleared.
    func refreshHome() { if homeShown { buildHome() } }

    private func buildHome() {
        let menu = NSApp?.mainMenu ?? buildMenu()
        func item(_ sel: Selector, run: Bool) -> HomeItem? {
            guard let m = menu.item(for: sel) else { return nil }
            return HomeItem(title: m.title, hint: m.keyHint, action: run ? { [weak self] in _ = self?.perform(sel, with: nil) } : nil)
        }
        let home = rootView.home
        home.start = Self.homeStart.compactMap { item($0, run: true) }
        home.shortcuts = Self.homeShortcuts.compactMap { item($0, run: false) }
        home.recent = recentRoots.prefix(HomeView.maxRecent).map { path in
            HomeItem(title: (path as NSString).lastPathComponent, detail: tildePath(path), action: { [weak self] in
                self?.openRecent(path)
                self?.refreshHome() // a folder that is gone was dropped
            })
        }
    }
}

func homeSelfTest() {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lide-home-\(getpid())").standardizedFileURL
    let suite = "lide-selftest-home-\(getpid())"
    let defaults = UserDefaults(suiteName: suite)!
    let lastRoot = UserDefaults.standard.string(forKey: "lastRoot") // openRoot and the test write it: keep the user's
    defer {
        alertSink = nil
        if let lastRoot { UserDefaults.standard.set(lastRoot, forKey: "lastRoot") } else { UserDefaults.standard.removeObject(forKey: "lastRoot") }
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: tmp)
    }
    func spin(_ secs: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: secs)) }
    let proj = tmp.appendingPathComponent("proj"), gone = tmp.appendingPathComponent("gone")
    try? FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
    let note = proj.appendingPathComponent("n.txt")
    try? "n\n".write(to: note, atomically: true, encoding: .utf8)

    // a) the decision
    let file = URL(fileURLWithPath: "/x/a.txt")
    func there(_ p: String) -> Bool { p == proj.path }
    precondition(decideLaunch(urls: [], lastRoot: nil, exists: there) == .home, "no urls, no lastRoot: home")
    precondition(decideLaunch(urls: [], lastRoot: gone.path, exists: there) == .home, "lastRoot gone: home")
    if case .reopen(let u) = decideLaunch(urls: [], lastRoot: proj.path, exists: there) { precondition(u.path == proj.path, "reopen path") } else { preconditionFailure("lastRoot there: reopen") }
    precondition(decideLaunch(urls: [file], lastRoot: nil, exists: there) == .open([file]), "a file argument: open")
    precondition(decideLaunch(urls: [file], lastRoot: proj.path, exists: there) == .open([file]), "urls win over lastRoot")

    func app(recents: [String]) -> AppDelegate {
        defaults.set(recents, forKey: "recentRoots")
        let d = AppDelegate()
        d.headless = true
        d.sessionDefaults = defaults
        d.buildWindow()
        return d
    }

    // b) applyLaunch shows home and it stays
    UserDefaults.standard.set(gone.path, forKey: "lastRoot")
    let d = app(recents: [proj.path, gone.path])
    d.applyLaunch([])
    precondition(d.homeShown && d.rootView.split.isHidden, "home is up, split hidden")
    precondition(d.window.title == "lide", "title while home is up: \(d.window.title)")
    spin(0.3)
    precondition(d.homeShown && d.rootView.split.isHidden, "home is still up after pending work")
    precondition(d.rootView.home.recent.map(\.detail) == [tildePath(proj.path), tildePath(gone.path)], "recent rows")

    // c) shortcut labels come from the menu
    let menu = d.buildMenu()
    let selectors = AppDelegate.homeStart + AppDelegate.homeShortcuts
    precondition(selectors.count == 6, "six actions")
    for sel in selectors {
        guard let m = menu.item(for: sel) else { preconditionFailure("\(sel) is in the menu") }
        precondition(!m.keyHint.isEmpty, "\(m.title) has a key hint")
        precondition(d.rootView.home.labels.contains { $0.0 == m.title && $0.1 == m.keyHint }, "home shows \(m.title) \(m.keyHint)")
    }

    // f) a recent folder that is gone: alert, row dropped
    var alerts: [String] = []
    alertSink = { alerts.append($0) }
    d.rootView.home.recent[1].action?()
    precondition(alerts.count == 1 && alerts[0].contains(gone.path), "alert for a deleted folder: \(alerts)")
    precondition(d.rootView.home.recent.map(\.detail) == [tildePath(proj.path)], "row removed")
    precondition(d.homeShown, "home stays after a failed recent")
    d.clearRecent(nil)
    precondition(d.rootView.home.recent.isEmpty, "Clear Recent empties the rows")
    alertSink = nil

    // d) a recent row opens the folder
    let d2 = app(recents: [proj.path])
    d2.applyLaunch([])
    d2.rootView.home.recent[0].action?()
    precondition(d2.search.root?.path == proj.path, "recent row opens its folder: \(String(describing: d2.search.root))")
    precondition(!d2.homeShown && !d2.rootView.split.isHidden, "home gone, split visible")
    spin(0.3)
    precondition(!d2.homeShown, "home stays gone")

    // e) a file opened with home up (like the servers.json editor) removes it
    let d3 = app(recents: [])
    d3.applyLaunch([])
    precondition(d3.homeShown && d3.rootView.home.recent.isEmpty, "home with no recents")
    d3.rootView.home.frame = NSRect(x: 0, y: 0, width: 800, height: 600); d3.rootView.home.layout()
    precondition(d3.rootView.home.headers.map(\.0) == ["Start", "Shortcuts"], "Recent is hidden when empty: \(d3.rootView.home.headers.map(\.0))")
    _ = d3.editor.open(note)
    precondition(!d3.homeShown && !d3.rootView.split.isHidden, "opening a document removes home")
    print("home selftest ok")
}
