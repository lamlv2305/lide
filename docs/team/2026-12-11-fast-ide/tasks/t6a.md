# t6a Editor area: tabs, find bar, diagnostics, definition, hover, completion
First: rebase onto latest feat/fast-ide. Read context.md ("Merged in B1", "Merged in B2"). Spine coder (you know Editor.swift).
Goal: inside the editor area it looks and works like Zed: TabBar above the editor, FindBar (Cmd-F, Cmd-G/Shift-Cmd-G, Esc), diagnostics (squiggle under range in severity color, gutter dot, message on hover), go-to-definition (Cmd-click, F12; other file opens + range selected), hover popover (mouse rest ~500 ms, Esc/mouse-move closes), completion popup (server trigger chars + Ctrl-Space; up/down, Tab/Enter accept via textEdit/insertText, Esc), status data.
Why: spec Goals 4, 5; Done checks 11, 12.
Files you may change: Editor.swift, Gutter.swift, Indent.swift, Languages.swift, new Sources/lide/EditorUI.swift (LSP UI glue), small fixes in Sources/lide/UI/* if a view needs it (say so). NOT main.swift, FileTree, Search, Git, Icons, Highlight.swift (t6b owns them now).
Code to look at: UI/TabBar.swift, FindBar.swift, Popovers.swift (HoverPopover, CompletionList move()/pick()), StatusBar.swift (StatusInfo); LSP.swift client definition/hover/completion + LSPHub.onDiagnostics/onStatus/statuses.
Contract for t6b/t6c (put these exact APIs in, even if simple):
- `EditorArea.onStatus: ((StatusInfo) -> Void)?` fired on selection change, doc switch, diagnostics change, LSP status change.
- `EditorArea` actions callable from a command palette: `showFind()`, `goToDefinition()`, `showHover()`, `triggerCompletion()`, `findNext()`, `findPrevious()`, `closeTab()`, `nextTab()`, `prevTab()`, `openFile(_ url: URL, select: NSRange?)`.
- `func runUICheck(path: String) -> Int32` (in EditorUI.swift): headless (offscreen window, no app activation), opens the file through EditorArea, waits for LSP, plants an error via a real edit, then checks diagnostics arrive + squiggle attribute present, definition opens/selects the right range, hover returns text, completion list shows items; prints "diagnostics: OK", "definition: OK", "hover: OK", "completion: OK" (or FAIL/ "SKIPPED (cut)"); returns exit code. t6c wires it to --ui-check.
Constraints: NEVER launch the GUI app. No blocking main on LSP replies. Drop stale replies (doc version/cursor moved). Large/read-only docs: no LSP UI. Keyboard: completion consumes up/down/Tab/Enter/Esc only while open.
Check: `swift build -c release 2>&1 | tail -20 && .build/release/lide --selftest && .build/release/lide --bench-edit /Volumes/T9/cache/lide-fixtures/big.go` (p95 still < 16) + run runUICheck via a temporary main.swift hook on /private/tmp/claude-501/s/862492551110/scratchpad/gomod/main.go (copy it to your own scratch first), then REVERT the hook. Paste output.
Drop order if late: completion -> hover (print SKIPPED (cut)).
Out of scope: window chrome, palettes, project panel, status bar placement.

Gate fixes:
- Cmd-F/Cmd-G/Shift-Cmd-G are menu-bound to performTextFinderAction (main.swift:382,:403-406, t6b keeps them). Override `performTextFinderAction(_:)` in EditorTextView (Indent.swift) and route by sender tag (1 show, 2 next, 3 prev, 12 replace) to the FindBar; set usesFindBar = false. Add `findNext()`, `findPrevious()` to the contract.
- Ctrl-Space is often taken by macOS input switching: also bind Opt-Esc for completion; definition also Ctrl-Opt-D (plus Cmd-click, F12).
- In UI/* you may edit ONLY FindBar.swift and Popovers.swift (t6b must not touch those).
- Indent guide color (Indent.swift:84, white 0.1) must follow appearance (invisible in One Light).
- Merge gate: runUICheck must print OK lines (via temporary hook) before you report done.

## Steps
- [x] 1. Tabs: TabBar over the editor (open docs, active, dirty dot, close, click to switch, middle/close button), Cmd-W close, Ctrl-Tab / Cmd-Shift-[ ] switch.
- [x] 2. FindBar in editor area (replace old find UI if any), matches highlighted with search match color as temporary attrs, count n/m.
- [x] 3. Diagnostics UI + onStatus counts.
- [x] 4. Definition, hover, completion.
- [x] 5. runUICheck; Check; Notes.

## Notes from coder
Check: release build ok, --selftest ok (new editorUISelfTest), bench-edit big.go p50 8.2 / p95 11.1-12.3 ms (< 16). runUICheck via a temporary main.swift hook (reverted) on a copy of the gomod scratch file, gopls: diagnostics OK (squiggle attribute, gutter dot, status errors=1), definition OK, hover OK, completion OK (list, Tab inserts the name), find OK.
What changed:
- EditorArea: TabBar (UI/TabBar.swift) + FindBar above the editor, own constraints. updateTabs feeds TabItem (icon, dirty). Right-click menu on the bar acts on the ACTIVE tab (TabBar is final and its hit test private; I did not edit it). EditorUI.swift holds the glue; EditorUIState holds find/hover/completion state.
- Contract APIs: onStatus, showFind, goToDefinition, showHover, triggerCompletion, findNext, findPrevious, closeTab, nextTab, prevTab, openFile(_:select:), runUICheck(path:). Also statusInfo(), emitStatus(). Old APIs (open, select, closeTabs, cycle, ...) unchanged for main.swift.
- Find: performTextFinderAction override in EditorTextView (tags 1/12 show, 2 next, 3 prev, 7 use selection), usesFindBar off, menu validation kept enabled. Matches computed off main on a copy (case/word/regex), highlighted as temporary backgroundColor attributes around the view, count n of m. Large docs (> 8 MB): no list, next/previous search an 8 MB window. Esc closes.
- Diagnostics: DiagMark temporary attribute (custom key lideDiag) so squiggles move with edits; EditorTextView draws the wave behind the text in the severity color; Gutter draws a dot per line (read back from the attributes); StatusInfo counts from the last publish.
- Definition (Cmd-click, F12, Ctrl-Opt-D), hover (500 ms rest, diagnostic message + LSP text, closes on mouse move/Esc/edit), completion (trigger on typing . and rust ::, Ctrl-Space or Opt-Esc; client side prefix filter; up/down/Tab/Enter/Esc only while open; textEdit or word-prefix replace through insertText so undo and LSP edits work; snippet placeholders stripped). Replies are dropped when doc, version or caret moved.
- Indent guide color follows appearance (black 0.1 on light).
- Edited outside my list: none in UI/*. LSP.swift untouched this time.
Limits: no replace in find (tag 12 just opens find). Right-click tab menu acts on the active tab. Cmd-hover underline not done. Visual look checked only by code (no GUI launch); squiggle/dots drawn in code paths exercised by runUICheck attributes, not by a bitmap.
