# Home screen

Status: APPROVED by human 2026-12-14
Size: S/M (startup + one new view). Not a risk area. Built after themes phase 1 merges (both touch main.swift).

## Why
Launching lide with nothing to open (no args, no last folder) forces the Open Folder sheet (main.swift:162).
The user wants a VS Code-like home screen instead, so lide opens without forcing a choice.

## Goals
- H1. Launch with no file/folder args and no existing last folder -> the window shows the home screen. No Open Folder sheet.
- H2. Launch with args, Finder/Dock opens, or an existing last folder -> same as today (last folder reopens). No home screen.
- H3. Home screen content, like VS Code's welcome page:
  - Start: "Open Folder…", "Open File…" (same actions as the File menu, with their shortcuts shown).
  - Recent: the recent folders lide already keeps (Session.noteRecent); click opens it. Hidden if empty.
  - Shortcuts: a short list: Go to File, Command Palette, Find in Files, Settings (real shortcuts read from the menu, not hardcoded).
- H4. Opening a folder or file from it replaces the home screen with the normal editor.
- H5. It follows the selected color theme (uses Style/Pal colors) and repaints on theme change.

## Non-goals
- Not shown after closing the last tab or folder (human chose "only on start").
- No "New File" (lide has no untitled documents; separate feature), no tips/news, no "show on startup" checkbox, no walkthroughs.

## Done checks
1. `swift build 2>&1 | tail -5` -> builds; `.build/debug/lide --selftest` -> exit 0, includes a home screen selftest line.
2. Selftest: with no args and no lastRoot, startup decides "home" (not open-folder); with a valid lastRoot it decides "reopen"; with a file arg it decides "open".
3. Render: `lide --render --home <dir> <anyproject>` -> <dir>/home-dark.png and home-light.png show Start, Recent, Shortcuts; no sheet.
4. Clicking a Recent entry (or a selftest calling its action) opens that folder and the home screen is gone.
5. Shortcut labels match the menu's key equivalents (selftest compares).
6. `lide --render --home --theme-dark Dracula <dir> <anyproject>` -> home-dark.png background #282a36, buttons follow the theme.
7. Opening a file from Settings (Edit servers.json) while home is up shows the file; home is gone (selftest).
