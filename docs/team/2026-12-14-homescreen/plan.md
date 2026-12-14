# Plan: home screen

## Approach
- Pure `decideLaunch` -> .open / .reopen / .home. .home shows a HomeView instead of the Open Folder sheet.
- HomeView: one StyledView, sibling of `split` in RootView, split hidden while shown. Sections: Start (Open Folder…, Open File… clickable, with shortcuts),
  Recent (clickable rows -> openRecent), Shortcuts (text only: Go to File, Command Palette, Find in Files, Settings; keys from menu keyHint).
- openRoot removes HomeView and shows split. themeChanged() restyles HomeView.
- --render --home for screenshots.

## Options rejected
- Overlay inside editor.view: leaves an empty file tree pane beside it; looks unfinished.
- Clickable Go to File / Find in Files rows: they no-op without a folder; text-only avoids dead buttons.
- Show after closing last tab: human said only on start.

## Tasks
One coder, one task: h1 (all in main.swift, Chrome.swift, new UI/Home.swift, Render.swift, a self test). Starts after themes phase 1 merges.

## Done-check coverage: h1 covers 1-6.

## Status board
- [ ] h1 home screen - merged <sha>
- [ ] security-reviewer: not needed (no risk area) - confirm at Gate
- [ ] verifier: all Done checks PASS
- [ ] reviewer: SHIP
Status: PLANNED (gated, waiting for human approval; builds after themes phase 1 merges)
