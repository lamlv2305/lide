# t6b Window chrome, palettes, --render
First: rebase onto latest feat/fast-ide. Read context.md ("Merged in B1", "Merged in B2"). You built UI/* and Search/FileIndex.
Goal: the window looks like Zed: unified full-size-content title bar (traffic lights inside, project name + git branch centered/left muted), project panel in panel color with 1px border, hover/selected rows like Zed, file icons kept; status bar at window bottom (StatusBar view, fed later by t6c); Cmd-P file finder and Shift-Cmd-P command palette using PalettePanel (+ FileIndex.search async); old SearchPanel restyled (project text search, Shift-Cmd-F) with Style; Theme (Highlight.swift) mapped to Style tokens so all old code follows One Dark/One Light by system appearance; `--render <dir> <project> [file]` headless flag.
Why: spec Goal 5; Done checks 9, 11.
Files you may change: main.swift, FileTree.swift, Search.swift, FileIndex.swift, Git.swift, Icons.swift, Highlight.swift (Theme only + flag-free), Sources/lide/UI/*, new Sources/lide/Render.swift. NOT Editor.swift, Gutter.swift, Indent.swift, Languages.swift, EditorUI.swift (t6a owns them now).
Code to look at: main.swift window setup (:51-66) and menus (:361); UI/*; Search.swift SearchPanel.
Constraints: NEVER launch the GUI app. Commands in the palette = existing menu actions (list them from the menu; each row shows its key hint). Editor-specific commands (find, definition, completion, tabs) come in t6c, leave a clear list to fill. Keep all existing CLI flags. Keyboard first; Esc closes palettes.
Check: `swift build -c release 2>&1 | tail -20 && .build/release/lide --selftest && .build/release/lide --render /private/tmp/claude-501/s/862492551110/scratchpad/shots /Volumes/T9/code/lide Sources/lide/main.swift` and Read the PNGs (dark + light; window with palette open in one shot). --render must build the REAL window offscreen (no app activation, no Dock icon, no visible window), render with cacheDisplay, then exit.
Out of scope: anything inside the editor area (t6a), status bar data (t6c).

Gate fixes:
- Do NOT rebind Cmd-F / Cmd-G / Shift-Cmd-G menu items (t6a routes performTextFinderAction to its FindBar).
- Theme: only ADD members or change values, never rename/remove (Editor/Gutter/Indent use Theme.x). Make members dynamic `NSColor(name:dynamicProvider:)` from Style so temporary attrs follow light/dark. Remove the hard-coded .darkAqua (main.swift:61) - follow system.
- Layer colors (cgColor) captured once must be refreshed in viewDidChangeEffectiveAppearance.
- Do NOT edit UI/FindBar.swift or UI/Popovers.swift (t6a owns them).

## Steps
- [ ] 1. Theme -> Style mapping; window chrome; project panel look.
- [ ] 2. Status bar placement at bottom (empty/default info until t6c).
- [ ] 3. Cmd-P + Shift-Cmd-P palettes (centered near top, keyboard), Shift-Cmd-F search restyle.
- [ ] 4. --render flag (Render.swift): shots main-dark.png, main-light.png, palette-dark.png. Iterate on looks with Read.
- [ ] 5. Check; Notes.

## Notes from coder
