# Context brief: themes (phase 1)

Read this first. Open other code only when this brief does not answer your question.
Spec: spec.md (same folder). Repo: lide, a macOS AppKit editor in Swift. No SPM dependencies (keep it that way).

## Merged so far (t1, deea22c)
- Sources/lide/UI/Themes.swift: `Themes.all` (14 Pals), `Themes.dark` / `Themes.light` (pref setters -> Style.picks.reload()), `Themes.named(_:dark:)`, `restyleViews(in:)`, `themeSelfTest()`.
- Style.swift: `Pal.name`, `Style.picks` (cached, reloads on UserDefaults change), `Style.preview: Pal?` (wins in pal()).
- `AppDelegate.themeChanged()` (main.swift) repaints all; NOTHING calls it on a pref change yet: t2 must call it after setting Themes.dark/light or Style.preview.
- --render accepts `--theme-dark <name>` / `--theme-light <name>`.
- Coder worktrees start from `main`, not feat/themes: first `git merge feat/themes` in your worktree.

## Commands
- Build + all self tests: `swift build 2>&1 | tail -20 && .build/debug/lide --selftest 2>&1 | tail -20` -> ends with "selftest ok" lines, exit 0.
- Release (what CI runs): `swift build -c release && .build/release/lide --selftest`. A release build traps silently; use the debug build to see which precondition failed.
- Screenshots: `.build/debug/lide --render <outdir> <project> [file]` writes main-dark / main-light PNGs (Render.swift sets window.appearance). Look at the PNG with the Read tool.
- No unit-test target: tests are `precondition` checks run by `--selftest`. One "file" of tests = one function, e.g. `searchSelfTest()`.
- Do NOT launch the GUI app many times (user rule). Use --selftest and --render. Kill anything you start by PID.

## Files
- Sources/lide/UI/Style.swift: `struct Pal` (all UI + syntax colors, `dark` flag, `color(for:)`), `Style.oneDark`, `Style.oneLight`,
  `Style.pal(appearance)` (:65-67, picks dark/light), `Style.current` (:68, no callers), `Style.dyn` (dynamic NSColor that calls pal()),
  `luminance`, `contrastFailures()` (:88, no callers, loops [oneDark, oneLight]; reuse for the theme self test). `StyledView` base (:120-126) restyles on appearance change.
- Sources/lide/Highlight.swift: `enum Theme` = dyn colors used by regex highlighting (static lets, fine as long as pal() reads the current theme). `selfTest()` at :141-238.
- Sources/lide/Editor.swift:657-666: tree-sitter paint takes `pal` ONCE and writes fixed colors as temporary attributes. See Gotchas for how a theme switch repaints.
- Sources/lide/main.swift: :15 selftest entry; :32-43 `keepingSettings` (snapshots a fixed list of UserDefaults keys around self tests: ADD new keys at :33-34);
  :86-88 effectiveAppearance observer -> `editor.paint(doc)` for every doc (only full repaint today); :97 settings.onChange -> applyFont + tree.refresh (no color repaint);
  :444-473 command palette commands (`extraCommands` (title, hint, run) in setupEditorCommands); :499-504 `setIconTheme` + View > File Icons submenu :595-606 (representedObject pattern), validateMenuItem :506 (checkmarks).
- Sources/lide/Settings.swift: Appearance pane :144-146 (one row "File Icons"); helpers rows() :246, row(title,note,control) :255, segmented() :278, apply{} :286-290 (change -> onChange() -> render()).
  NSPopUpButton built inline: font family :157-162, handlers :292-298 (indexOfSelectedItem). Copy that.
- Sources/lide/Icons.swift:11-13: pref pattern: computed static over a UserDefaults key ("iconTheme").
- Sources/lide/UI/Chrome.swift:117-139: `palettes.show(in:placeholder:items:filter:onQuery:onPick:)`; PaletteHost takes PalettePanel.onCancel to hide(); click-outside catcher also hide(). onPick hides then picks.
- Sources/lide/UI/Palette.swift: ListView.selected (:16, didSet only redraws), up/down -> list.move (:134-135), Esc -> onCancel (:137), PalettePanel.restyle (:117, CALayer cgColor).
- Places that read the palette directly (must follow the selected theme):
  Gutter.swift:41-42 HARDCODED line-number/git colors (Theme.hex(0x858585)...) -> use Pal.lineNo/lineNoActive/gitAdd/gitMod/gitDel (human approved the visible change for defaults); Gutter.swift:101;
  Indent.swift:153,270; EditCommands.swift:279; EditorUI.swift:698,933; LSPFeatures.swift:124,245; Chrome.swift:31,74;
  UI/Preview.swift:8 HARDCODED `dark ? Style.oneDark : Style.oneLight` and :22 `Style.oneDark.muted`; Popovers.swift:12 (layer).
  Tests at EditorUI.swift:1415,1423 pass Style.oneDark explicitly (fine to keep).
- Languages.swift:116-125: `pal.known` (LSP token colors on top of tree-sitter).

## Excerpt: Style.swift
```swift
struct Pal {
    let dark: Bool
    let bg, panel, bar, border, borderVariant, focus: NSColor
    let text, fg, muted, placeholder, accent: NSColor
    let selection, currentLine, lineNo, lineNoActive, selectedRow, hover, searchMatch: NSColor
    let error, warn, info, hint, gitAdd, gitMod, gitDel: NSColor
    let syntax: [String: NSColor]   // keys: keyword string string.escape string.special function function.method type comment
                                    // number boolean constant variable variable.parameter property operator punctuation
                                    // punctuation.bracket tag attribute escape constructor label module namespace
    func color(for capture: String) -> NSColor // walks "a.b.c" -> "a.b" -> "a" -> fg
}
static func pal(_ a: NSAppearance?) -> Pal { a?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? oneDark : oneLight }
static func dyn(_ f: @escaping (Pal) -> NSColor) -> NSColor { NSColor(name: nil) { f(pal($0)) } }
```

## Conventions
- Terse Swift, few comments, `// ponytail:` marks a deliberate shortcut. Style example: Sources/lide/UI/Style.swift.
- Prefs = computed static over UserDefaults (Icons.swift:11-13). Every new key goes into keepingSettings (main.swift:33-34).
- New self test = `func xSelfTest()` with preconditions + `print("x selftest ok")`, called from selfTest() near Highlight.swift:153.
- Commit messages: short imperative sentence, like "Let users add language servers in servers.json".

## Gotchas
- A palette change WITHOUT an appearance change triggers nothing today. A theme switch must: per doc set `d.painted = .init()` then `paint(d)`
  (like EditorUI.swift:494; onScroll at Editor.swift:495 repaints the rest when scrolled — do NOT highlight whole docs), restyle + needsDisplay on every
  StyledView in the window AND in `window.childWindows` (SearchWindow, Search.swift:155,184,230), re-set dyn backgrounds (FileTree.swift:45,53, Editor.swift:177-180),
  gutters, text views (background/insertion/selection), tree.refresh(), `closePopups()` for hover/completion (their colors are fixed at build), palette restyle.
- Unverified: whether AppKit re-resolves a dyn NSColor when only its provider output changes. Re-set colors explicitly; don't rely on it.
- `pal()` runs on every dyn color resolve: keep two cached Pals (dark pick, light pick) updated by the pref setters; no UserDefaults read or name lookup per resolve.
- Never `defaults write` the user's real domain. Render.swift:8-12 treats every non-`--` arg as positional, so `-themeDark X` breaks --render: t1 adds a `--theme-dark <name>` / `--theme-light <name>` option to --render (sets the pref via the setter for that run, restores after).
- Cache staleness: keepingSettings (main.swift:39) and some tests (main.swift:335) write UserDefaults directly, skipping setters. Rebuild the cached Pals on `UserDefaults.didChangeNotification`; test: write the key directly -> pal() follows.
- Offscreen window tests must set `window.appearance` explicitly (CI runner may be in light mode).
- There is no status-message API today (no flash/toast). t2 adds a minimal one in StatusBar.swift if needed.
- `Pal.dark` drives logic (indent guides, NSAppearance for previews) -> every theme must set it right.
- One Dark / One Light values must stay exactly as they are.
- Settings window uses system colors (standard AppKit): leave it.
