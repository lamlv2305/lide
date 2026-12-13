# Brief: lide fast IDE
Read this first. Open other code only when this does not answer your question.
Spec: spec.md (same folder). Repo: ~/Documents/solo/lide (was /Volumes/T9/code/lide). Branch: merged to main 2026-12-13, feat/fast-ide deleted.

## Files (Sources/lide/)
- main.swift: AppDelegate, window (NSSplitView tree | editor, :51-66), CLI flags (:15 --selftest, :16 --lsp-check, --edit-check, --search-check, --snap, --trace), menus (:361).
- Editor.swift: `enum Lang` (:3, go/js/jsx/ts/tsx/md/json/yaml; `init?(_ url:)` :6, `lspId` :20, `server` :33), prefs font (:43), `Doc` (:59, one per open file: NSScrollView+EditorTextView+UndoManager+Gutter, line starts cache, LSP tokens, git marks), `EditorArea` (:303, open :332, paint :431, textDidChange :461, save :574).
- Indent.swift: indent prefs (:9-19), `Indent.detect`, `EditorTextView: NSTextView` (:82, indent guides in drawBackground :86-111).
- Gutter.swift: `OverlayScrollView` (:19), `Gutter: NSRulerView` (:25, line numbers + git bars), lineDiff Myers (:105-165).
- Highlight.swift: `Theme` colors (:5-37), regex `Rule`s per lang (:49-98), `spans()` (:100), `lineStarts` (:124), `decodeTokens` (:139), `selfTest()` (:155).
- LSP.swift: `LSPHub` (:4, one client per server cmd), `shellPath()` (:56), `LSPClient` (:76, init(exe:args:root:path:) :88), JSON-RPC framing send :212 / receive :220, handle :240, `lspCheck` (:256).
- FileTree.swift (NSOutlineView, lazy), Search.swift (shells out to rg; RgRun :68, SearchPanel :113), Git.swift (git status porcelain off main), Icons.swift + IconData.swift (file icons).
- make-app.sh: release build -> build/lide.app (binary + Info.plist with document types, ad-hoc codesign), then installs /Applications/lide.app (lsregister) and ~/.local/bin/lide (`open -a /Applications/lide.app "$@"`). Opens from Finder/Dock/window drops/argv all go through AppDelegate.open(_:): folder -> project, files -> tabs (project = file's folder only if none open). Covered by openSelfTest.

## How it works now (key facts)
- TextKit 1 NSTextView, non-contiguous layout (Editor.swift:166-167), no wrap, width from widestLine.
- Open: `String(contentsOf:)` sync on main (Editor.swift:335), `tv.string = text` (:210), widestLine full scan (:212), applyFont full range (:240).
- Doc is NSTextStorageDelegate; `didProcessEditing` (:288) patches line starts (O(lines) per edit, :106-121) and shifts tokens.
- textDidChange debounces paint + LSP change + gutter by 120 ms (:471-479).
- Paint: regex spans; whole doc if <= 300k chars (Doc.largeFile :134) else viewport +-20k chars. Colors set as real textStorage attributes (:439-445).
- `textView.string` (Swift String bridge, likely O(n) copy) is called in isLarge :135, :148, :434, :468, Gutter.swift:65, Indent.swift:89, LSP.swift:180,:192. Use `textStorage.string as NSString` / `(tv.string as NSString)` patterns carefully; measure.
- LSP: full-text didChange JSON on main (LSP.swift:161-163). Reader parses JSON off main, handle on main (:235). Requests before init queued (whenReady :144). Stale replies dropped by version (:190).
- shellPath(): env PATH + `$SHELL -ilc` + /opt/homebrew/bin + /usr/local/bin + ~/go/bin. New: env `LIDE_LSP_PATH` overrides all of it.

## Signatures (verbatim)
- Editor.swift:59 `final class Doc: NSObject, NSTextStorageDelegate {`
- Editor.swift:67 `var tokens: [(NSRange, String)] = [] // latest LSP semantic tokens`
- Editor.swift:159 `init(url: URL, text: String) {`
- Editor.swift:288 `func textStorage(_ ts: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int)`
- Editor.swift:303 `final class EditorArea: NSObject, NSTextViewDelegate {`
- LSP.swift:88 `init(exe: String, args: [String], root: URL, path: [String]) {`
- Highlight.swift:139 `func decodeTokens(_ data: [Int], lineStarts: [Int], legend: [String], length: Int) -> [(NSRange, String)]`

## Frozen Doc interface during B1 (t1 must keep, t3 may only call these)
- `Doc(url: URL, text: String)` sync init (headless use in lspCheck).
- `d.starts: [Int]` line start UTF-16 offsets (may be computed lazily, must be correct when read).
- `d.position(...)` and `d.paintWindow()` as today (Editor.swift), `d.textView`, `d.lang`, `d.url`, `d.version`.
- t1 may add `d.text: NSString` snapshot; t3 must not rely on it. Merge order: t1 first, then t3 rebases.

## Tree-sitter facts (research, 2026-12-11)
- Core v0.27.2 (MIT). Vendor lib/include/tree_sitter/api.h + lib/src/** (skip wasm-stdlib). Compile ONLY lib/src/lib.c (amalgamation; others are #included -> exclude or duplicate symbols). Wasm off by not defining TREE_SITTER_FEATURE_WASM. Defines: _POSIX_C_SOURCE=200112L, _DEFAULT_SOURCE, _DARWIN_C_SOURCE; headerSearchPath src; C11. ABI accepts 13-15.
- Grammars (MIT): go v0.25.0 (no scanner.c), rust v0.24.2, javascript v0.25.0 (+highlights-jsx.scm), typescript v0.23.2 (ABI 14; typescript/src + tsx/src + common/scanner.h, scanners include "../../common/scanner.h" keep layout).
- Tarballs: https://codeload.github.com/tree-sitter/<repo>/tar.gz/refs/tags/<tag>. Not byte-stable -> pin tag commit SHA + sha256 of each vendored file.
- Query concat order: TS = ts highlights + js highlights; TSX = ts highlights + js highlights-jsx + js highlights.
- Encoding TSInputEncodingUTF16LE: byte offset = UTF-16 unit * 2 = NSRange * 2.
- Incremental: ts_tree_edit(tree,&edit) then ts_parser_parse(parser, oldTree, input). ts_tree_get_changed_ranges for repaint.
- Query: ts_query_new, ts_query_cursor_set_byte_range (visible range), ts_query_cursor_exec, ts_query_cursor_next_capture, ts_query_capture_name_for_id. Predicates (#match? #eq? #any-of? #not-*) are NOT applied by C core: read with ts_query_predicates_for_pattern and filter yourself; cache compiled regexes.
- Reference only (not a dep): github.com/tree-sitter/swift-tree-sitter.

## Zed One Dark (zed assets/themes/one/one.json)
editor bg #282c33; panel/tab bar/inactive tab #2f343e; title+status bar #3b414d; border #464b57, variant #363c46, focused #47679e; UI text #dce0e5; editor fg #acb2be; muted #a9afbc; placeholder #878a98; accent/cursor #74ade8; selection #74ade83d; current line #2f343ebf; line no #4e5a5f, active #d0d4da; selected element #454a56; hover #363c46; search match #74ade866; error #d07277 warn #dec184 info #74ade8 hint #788ca6; git add #a1c181 mod #dec184 del #d07277.
Syntax: keyword #b477cf string #a1c181 function #73ade9 type #6eb4bf comment #5d636f number/boolean #bf956a constant #dfc184 variable #acb2be property #d07277 operator #6eb4bf punctuation #acb2be bracket #b2b9c6 tag #74ade8 escape #878e98.
One Light: bg #fafafa panel #ebebec bars #dcdcdd border #c9c9ca text #242529 muted #58585a accent #5c78e2 selection #5c78e23d; keyword #a449ab string #649f57 function #5b79e3 type #3882b7 comment #a2a3a7 number #ad6e25 constant #c18401 property #d3604f.
Layout: unified title bar (traffic lights inside, project name + git branch), left project panel, flat 32px tabs (active = editor bg, no bottom border), status bar (diagnostic counts left; line:col, language, LSP status right), centered palettes near top (8px radius, 1px border, soft shadow, selected row #454a56, key hints muted right), find bar on top of editor, squiggly diagnostics, popovers 6-8px radius. Spacing 4/6/8/12/16; flat, borders over shadows.

## Merged in B1 (APIs for later tasks)
- TreeSitter.swift (t2): `TSLang` (go rust js jsx ts tsx), `TSDoc(lang, text: NSString)`, `edit(range: oldRange, newLength:, text: newWholeNSString) -> [NSRange]` changed ranges, `highlight(NSRange) -> [(NSRange, String)]` document order (later wins), `treeSitterSelfTest()`, `treeSitterBench()` (delete ok). Line starts kept inside TSDoc (O(lines) patch per edit). 2 MB TS: parse 324 ms, 100-line highlight 3.4 ms, 1-char edit 9.5 ms.
- LSP.swift + LSPTypes.swift (t3): client `openDoc(url:langId:text:version:snapshot:)`, `edit(url:editedRange:delta:text:version:)` (call once per edit from didProcessEditing; no token request), `close(url:)`, `definition/hover/completion(url:line:col:...done:)`; `LSPHub.onDiagnostics`, `onStatus`, `statuses`; attach(server:langId:) overrides; `lspSelfTest()` (runs in lspCheck). Old attach/changed/closed still work (full sync).
- UI/ (t4): Pal, Style (`Style.pal(appearance)`, `color(for: capture)` with dot fallback), StyledView, TabItem/TabBar, StatusInfo/StatusBar, ListRow/ListView/PalettePanel/fuzzyFilter, CardView/HoverPopover/CompletionList (move()/pick()), FindOptions/FlatButton/FindBar, `renderUIPreview(to:)`.
- Worktrees start from e91fcd7 (origin/main), NOT feat/fast-ide: every coder must `git rebase feat/fast-ide` first.

## Merged in B2
- Languages.swift (t5): `LanguagePack` table, `Lang` = thin wrapper over a pack (go rust js jsx ts tsx md json yaml). Per-Doc tree-sitter session (SyntaxState, startSyntax, syntaxEdited, takeRepaint). Colors: `Style.pal(appearance).color(for: capture)` as temporary attributes; LSP tokens on top for type/function/method/enumMember/parameter/property only.
- Editor.swift: didProcessEditing -> client.edit per edit; debounced path only refreshTokens. Doc.readOnlyReason (invalid UTF-8), Doc.large (> 8 MB: no TS, no LSP), Doc.loaded. main.swift `alertSink` for headless tests.
- Search.swift/FileIndex.swift (t7): `RgRun.start(args, exe:, parse:, onBatch:, onEnd:)`, `cancel()`; `FileIndex.shared.paths/refresh/search(root, query, limit, done:)`, `FileIndex.rows(paths, query:) -> [ListRow]`; `searchSelfTest()`, `searchBench(root:)` (run on main). PalettePanel filter is sync: use FileIndex.search and set items in done.
- Bench numbers: 100 MB first chunk ~30-60 ms; big.go edit p95 ~11 ms.

## Merged in B3
- EditorUI.swift (t6a): EditorArea.onStatus, showFind, findNext, findPrevious, goToDefinition, showHover, triggerCompletion, closeTab, nextTab, prevTab, openFile(_:select:), runUICheck(path:) -> Int32, editorUISelfTest. Squiggles = temp attribute + custom draw in EditorTextView. Find has no replace.
## After the merge (2026-12-13)
- Settings.swift: sidebar SettingsWindow (Editor incl. indent rows + word wrap, Appearance, Language Servers with install commands); `show(_ section:)`, `reload()`. Prefs.wordWrap in Indent.swift.
- Status bar: StatusInfo (position, indent, encoding, eol, lang, lsp + lspLook); `StatusBar.onClick(Click) -> NSMenu?` for .position (Go to Line, Ctrl-G), .indent, .eol, .lsp. Menus built by EditorArea.indentMenu/eolMenu/lspMenu (EditorUI.swift).
- Per-doc: Doc.crlf (typed/pasted text follows it, EditorTextView.insertText/readSelection), Doc.indentOverride, mutable Doc.lang (EditorArea.setLanguage), SyntaxState.reset()/gen.
- LSPHub.find/exe(for:)/version(for:)/restart(_:files:); EditorArea.restartServer. indentBlock (Tab/Shift-Tab on blocks) in Indent.swift.
- Chrome (t6b): UI/Chrome.swift RootView (TitleBar | ChromeSplit | StatusBar), PaletteHost, AppDelegate.extraCommands (title, hint, run), rootView.status.info, Render.swift --render <dir> <project> [file].

## Commands
- Build: `swift build 2>&1 | tail -30` (release: `swift build -c release`).
- Tests: `.build/debug/lide --selftest` -> prints "selftest ok" (precondition crash = fail). Add new checks to selfTest or a function it calls.
- LSP: `.build/debug/lide --lsp-check <file.go>` (needs gopls on PATH; here ~/go/bin/gopls). rust-analyzer and typescript-language-server installed 2026-12-13 (user asked). Global typescript is 7.x (no tsserver.js): TS checks need a project with its own typescript in node_modules. --ui-check/--lsp-check pass for .go .rs .ts.
- Benches (after t1): `.build/release/lide --bench-open <file>`, `--bench-edit <file>`. Fixtures: `scripts/gen-fixtures.sh <dir>`; put fixtures in a scratch dir, never in the repo.
- App bundle: `./make-app.sh`.

## Rules / gotchas
- NEVER launch the GUI app (no `open`, no running lide without a headless flag, no --edit-check/--snap). Headless flags only.
- No SwiftPM dependencies. Third-party = vendored source under ThirdParty/ with LICENSE + SOURCES.md + SHA256SUMS.
- No runtime downloads, no dlopen, no loading code from disk. Language packs are compiled in.
- Never read NSTextStorage off the main thread. Copy (immutable NSString/Data) then hand to background.
- Prefer layout-manager temporary attributes for highlight colors (no edit notifications, no undo noise).
- Style: small files, terse Swift, `ponytail:` comments for known shortcuts (e.g. LSP.swift:163). Keep existing flags working.
- Swift language mode 5 (Package.swift). macOS 14+.
