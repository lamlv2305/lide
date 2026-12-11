# t6c Wire status bar, editor commands, --ui-check (after t6a + t6b merged)
Owner: t6b coder. Files: main.swift, Render.swift.
Steps: editorArea.onStatus -> StatusBar; add t6a's EditorArea actions to the command palette with key hints; add `--ui-check <file>` flag calling runUICheck(path:) and exit with its code; --render opens a .go file with a planted error (copy of fixture) so squiggle + status count show. Check: build, --selftest, --ui-check on a scratch copy of gomod/main.go, --render, Read PNGs.
