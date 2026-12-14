# Context brief: home screen

Read this first. Open other code only when this brief does not answer your question. Spec: spec.md. Paths relative to Sources/lide/.
Themes phase 1 (docs/team/2026-12-14-themes) merges first: it adds `themeChanged()` in main.swift. The home view must restyle there too.

## Commands
- `swift build 2>&1 | tail -20 && .build/debug/lide --selftest 2>&1 | tail -20` -> exit 0. Release traps silently; debug shows the failed precondition.
- Screenshot: `.build/debug/lide --render <outdir> <project> [file]` (Render.swift). Look at PNGs with Read. Don't launch the GUI app repeatedly; kill by PID.

## Startup (main.swift:156-163)
argURLs = non-"-" args that exist; `launchURLs` (main.swift:340-344, Finder/Dock opens before the window exists).
non-empty -> open(...); else lastRoot ("lastRoot" in UserDefaults) exists -> openRoot; else `DispatchQueue.main.async { self.openFolder(nil) }`  <- replace with home.
Make it testable: a pure decide function (e.g. enum Launch { open([URL]), reopen(URL), home }) taking urls, lastRoot, exists-closure.
`--snap` path (main.swift:166) also starts with no root.

## Layout
- RootView (UI/Chrome.swift:36-66) lays out titleBar, `split` (tree.scroll | editor.view, main.swift:90-93), status. Plan: home view is a sibling of split laid out in the same frame; split hidden while home is up.
- `openRoot` (main.swift:358) is reached by most open paths (open(), openFolder :373, openFile :382, openRecent). NOT by Settings "Edit servers.json" (main.swift:131 calls editor.open directly). So hide home in openRoot AND when the editor shows a doc (e.g. editor.onTabs).
- Recent rows go stale: openRecent on a missing folder alerts + drops it (Session.swift:184-189); clearRecent (Session.swift:181). Rebuild rows from recentRoots after both. In tests set `alertSink` first, else alert() runModal (main.swift:55-59) hangs.
- openRoot writes the real "lastRoot" (main.swift:361) and resets LSPHub: tests save/restore lastRoot like sessionSelfTest.
- Tree pane width: split's setPosition runs while hidden (Chrome.swift:66); check the first openRoot render from home.
- ⌘W on home with no docs must not quit the app (applicationShouldTerminateAfterLastWindowClosed returns true, main.swift:548). Find what ⌘W does with no docs today; keep or make it a no-op; note it.
- Title: window.title / titleBar.project only set in openRoot (main.swift:360-361): set "lide" (or "Welcome") while home is up.
- Nil root is safe today: showFilePalette :412, SearchPanel.show (Search.swift:227), saveSession (Session.swift:143) guard and no-op; statusInfo() empty (EditorUI.swift:329).

## Data and actions
- Recent: `AppDelegate.recentRoots` (Session.swift:122), key "recentRoots" in `sessionDefaults` (main.swift:72; nil when headless, :71). Display with `tildePath()` (Session.swift:109). Open with `openRecent(_ path: String)` (Session.swift:184: alerts and drops a missing folder).
- Menu (buildMenu main.swift:554-589): openFolder(_:) ⌥⌘O, openFile(_:) ⌘O, goToFile(_:) ⌘P, commandPalette(_:) ⇧⌘P, findInFiles(_:) ⇧⌘F, showSettings(_:) ⌘,.
- Shortcut text: `NSMenuItem.keyHint` (UI/Chrome.swift:164-168); `NSMenu.commands()` (:152) walks the menu. Find an item by action selector in NSApp.mainMenu, read .keyHint. Never hardcode shortcut strings.

## Style
- StyledView (UI/Style.swift:121-126): flipped, `pal`, restyle() + needsDisplay on appearance change. Override restyle() only for CALayer colors (CardView, UI/Popovers.swift:12).
- Copy: ListView (UI/Palette.swift:14-56, drawn rows + right hint + mouseDown -> row), FlatButton (UI/FindBar.swift:6-37, hover + onClick), TitleBar.draw (UI/Chrome.swift:12-23).
- Helpers: Style.text / Style.symbol (Style.swift:102-117), Style.ui, uiSmall, s8, s12, rowH.

## Tests
- Full-app offscreen pattern: sessionSelfTest (Session.swift:209-236): AppDelegate(), headless = true, sessionDefaults = UserDefaults(suiteName: "lide-selftest-<pid>"), buildWindow(); save/restore lastRoot; remove suite in defer.
- Add `homeSelfTest()` to the chain (EditorUI.swift:1391-1403 list). keepingSettings (main.swift:32-43) protects listed keys.

## Render gotchas
- Render.swift:9 rejects unknown "--" flags, :12 needs 2-3 positionals. Add `--home`: exact command `lide --render --home <dir> <anyproject>` -> writes <dir>/home-dark.png and home-light.png. Skip openRoot, assign the seeded temp sessionDefaults AFTER `headless = true` (its didSet nils it, main.swift:70), remove the suite after, exit before diag/hover code (:58+). Must combine with themes' `--theme-dark <name>`.
