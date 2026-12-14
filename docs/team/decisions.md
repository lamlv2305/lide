# Decisions

## 2026-12-11 Commit baseline on main locally, do not push
- Chosen: commit user's uncommitted work on main as baseline (user said ok), all new work on feat/fast-ide. No push: leader rule, human pushes.
- Risks accepted: none. Who: leader.

## 2026-12-11 Plan: split by file ownership, tree-sitter vendored, LSP from PATH
- Chosen: spine coder owns Editor/main/Gutter/Indent/Highlight (t1->t5->t6); side tracks t2 vendor+wrapper, t3 LSP.swift, t4 icon+views in B1. LSP incremental sync via per-doc shadow copy. Benches force layout+display.
- Rejected: feature split (conflicts in Editor.swift); SwiftTreeSitter dep (supply chain); TextKit 2 rewrite (deadline); runtime LSP download (user said PATH only).
- Risks accepted: trust anchor for vendored grammars is GitHub only (gh api + release page) - no better source; commit SHAs pinned. Rust/TS LSP unverified end to end (not installed). Who: leader (human delegated).
- Negative rounds: 3, final verdict: PROCEED-WITH-FIXES (3 lows fixed in plan).

## 2026-12-11 Split t6 into t6a (editor area) / t6b (chrome) / t6c (wiring)
- Chosen: two coders in parallel by file ownership, contract APIs in t6a.md, wiring in t6c after both merge.
- Rejected: single serial t6 (slower, less review/fix buffer before 10:00).
- Risks accepted: none open; Cmd-F menu routing, Ctrl-Space conflict, Theme rename breakage, UI/* overlap all fixed in task files. Who: leader.
- Negative rounds: 2, final verdict: PROCEED.

## 2026-12-11 Security: restricted mode for untrusted folders (HIGH-1) + mediums
- Chosen: per-doc LSP gate on resolved path components inside trusted roots (path+dev+inode, refuse / and ~); one-click trust; CLI flags trust for the run only; GOTOOLCHAIN=local; PATH absolute-only minus project dirs; symlink/regular-file/cap on open; read error -> read-only; git skip on repo filter config; framing bounds; save mtime check.
- Rejected: per-root-only gate (bypass via Cmd-O / definition into other folders); no gate (opening a repo could run its code via rust-analyzer/tsserver).
- Risks accepted: full env passed to child processes (user's own env, normal for editors). Trust by path+inode can still be fooled by same-inode reuse (very unlikely). Who: leader.
- Negative rounds: 2, final verdict: PROCEED.

## 2026-12-11 Accept check 9 as PARTIAL
- Chosen: rely on --render offscreen PNGs of the real window (dark/light, palettes, diagnostics, hover, completion, restricted) for UI evidence; human checks the live app once.
- Rejected: granting Screen Recording permission / more GUI launches (needs the human; memory note: no GUI spam).
- Risks accepted: live-window-only bugs (focus, real key events, drag in title bar) unverified. Who: leader; human to confirm.

## 2026-12-11 Keep extra server search dirs (/opt/homebrew/bin, /usr/local/bin, ~/go/bin) after PATH
- Chosen: keep (baseline behavior). GUI apps launched from Dock get a minimal PATH; these are the standard install dirs of the user's own tools. All entries absolute, sanitized (no project dirs), no downloads. "Only on PATH" = user-installed servers, not fetched by lide.
- Rejected: strict env PATH only (servers often not found when launched from Dock/Spotlight).
- Risks accepted: a binary in those dirs shadows nothing in PATH (they come after PATH). Who: leader; human may override.

## 2026-12-11 Accept ~40 ms first-layout stall on 2 MB TS open
- Chosen: quick prefix colors on visible screen only (first colors ~47 ms, stall 37-44 ms, under the 50 ms spec limit).
- Rejected: delaying quick colors until load done (first colors ~120 ms, misses 100 ms target).
- Risks accepted: ~17 ms is AppKit first layout of colored text; margins thin under machine load (bench-edit p95 ~12 ms quiet, up to ~16-19 ms at load 6). Who: leader.

## 2026-12-11 Clarify Done check 3 wording
- Chosen: judge "first-chunk block ms" against the 300 ms first-screen target and "max stall after first chunk ms" against 50 ms (spec intent: first screen < 300 ms, never blocked > 50 ms while the rest loads). Bench labels were renamed in r1.
- Who: leader.

## 2026-12-11 Drop r7 (--live-shot) and keep check 9 PARTIAL
- Chosen: do not merge r7; own-window capture is blank without Screen Recording permission (1 launch tried, self-exited).
- Rejected: merging unproven capture code (dlsym lookup of deprecated API).
- Risks accepted: live window behavior verified only by offscreen --render of the real window. Human to check live once. Who: leader.

## 2026-12-11 Revert r7 that slipped in with r10 merge; accept Replace All apply cost
- r7 commit 3c93faa rode in with the r10 merge (same worktree branch). Reverted per the earlier decision. Lesson: check `git log feat..branch` before each merge.
- Replace All: build off main, apply as ONE edit from first to last match -> ~0.5 s main block for thousands of matches in 0.8-2 MB files (reparse + LSP edit of span). Accepted: rare explicit action, capped by 8 MB, correct result, one undo step. Upgrade path: per-match edits in one undo group with batched reparse. Who: leader.

## 2026-12-14 Themes phase 1 plan (built-in themes + picker)
- Chosen: Pal gets a name; 14 built-ins in Swift; new themes via a builder that derives UI-only colors from published base colors; two prefs (dark/light pick) cached in statics, rebuilt on UserDefaults change; one themeChanged() repaint (painted reset, not whole-doc highlight) proven by an offscreen-window self test; palette preview cleaned up by one onClose(picked:) on every hide path; --render gets --theme-dark/--theme-light.
- Rejected: window.appearance toggle to force repaint (breaks follow-system, misses syntax); full hand-written Pal per theme (3x data, invented colors); bundled JSON resources now (phase 2 adds parsing); defaults write for proofs (touches user prefs).
- Risks accepted: derived UI colors may look a bit off vs each theme's own app (leader; contrast test bounds it). Gutter follows theme for all themes, One Dark/Light gutters change (human chose A). Solarized Light body text 4.13:1 kept as published, exempt by name (human delegated, leader chose: fidelity to the theme over a modified color).
- Negative rounds: 2, final verdict: PASS-with-fixes (fixes applied).

## 2026-12-14 Home screen plan
- Chosen: pure decideLaunch + one applyLaunch used by startup and test; HomeView as sibling of split (split hidden); Start + Recent clickable, Shortcuts text-only with keys from menu keyHint; hidden on openRoot and when a doc shows; --render --home.
- Rejected: overlay inside editor area (empty tree pane beside it); clickable Go to File / Find in Files (no-op without folder); show after last tab closes (human: only on start); New File (no untitled docs in lide).
- Risks accepted: brief home flash when Finder opens a file after the window exists (leader; better than today's stuck sheet).
- Negative rounds: 2, final verdict: PASS-with-fixes (fixes applied).

## 2026-12-14 Themes phase 2 (theme files)
- Chosen: built-ins stay fixed (Themes.builtin), Themes.all = built-ins + loaded; pure parse(text) per format (Zed via JSONSerialization .json5Allowed, hand-written Base16 line reader and TOML subset); caps: 1 MB per file, 100 files, 80-scalar names; read with O_NONBLOCK + fstat; headless runs (tests, --render) never read ~/.config/lide/themes; FSEvents on the folder or a near parent, 0.3 s debounce, reload on main; a picked theme whose file is gone falls back to the default, the pref is kept.
- Rejected: VS Code format, deps, YAML anchors/aliases, multi-line TOML strings.
- Risks accepted: loading runs on main (worst case ~100 x 1 MB, seconds; normal folders are tiny). Tests leave empty prefs plists in ~/Library/Preferences (all suites, pre-existing).
- Decided (human, 2026-12-14: keep both as is): a file theme whose name equals a built-in is skipped with an error (Zed's own one.json loads nothing, gruvbox.json loses 2). Helix `inherits` to another Helix file stays ignored per spec: 48 of 218 upstream Helix themes fail ("no colors found") and some light variants (catppuccin_latte, tokyonight_day) come out as dark copies of their built-in parent.

## 2026-12-14 UI polish (branch feat/ui-polish, on feat/themes)
- Human chose: VS Code layout for the whole window; title bar shows "file — ~/path" centered; folder menu = Reveal in Finder, Find in Folder, New File/Folder, Rename, Move to Trash, Open in Terminal (no Copy Path); Settings as shadcn-style cards.
- Chosen: window buttons centered by an empty unified-compact toolbar (bar stays 38px, not VS Code's 35, so AppKit centers them; no hand-moved buttons); VS Code metrics from microsoft/vscode CSS: tabs 35 with an accent line on the active tab, view title 35, section header 22, list rows 22, status bar 22; colors stay the theme's Pal (no new fields, no blue status bar); Settings cards in the editor bg on the panel color, native controls; tree file actions refuse when an affected file has unsaved changes; Move to Trash has no confirm (recoverable, like Finder's ⌘⌫); tests use promptSink/trashSink, never the real Trash.
- Not done: activity bar, status bar items restyle, inline rename in the tree.
- Mockup (claude.ai artifact "lide UI redesign") accepted as the look. Chosen: VS Code's Dark Modern / Light Modern added as built-in themes (not yet the default); Settings controls custom-drawn shadcn-style (Toggle, SelectButton with native menu, Segments, NumberStepper, OutlineButton); title bar stays 38px; real file icons and native NSMenu kept (the mockup's colored squares and shortcuts were stand-ins).
- Human chose (2026-12-14): Dark Modern / Light Modern are the default themes; build the activity bar, breadcrumb bar, title search box and Settings search; install help = copy the official command + open the official page (lide never runs installers); servers for Swift, C/C++, Python, Solidity, Java, Lua, Ruby, Zig, Bash.
- Chosen: the title text moved into the search box (still "file — ~/path"); the git branch moved to the status bar; the activity bar's Git icon lists changed files in a menu (no source-control view); Settings controls update in place (no page rebuild, focus kept).
- Chosen (LSP detect): each language lists official servers in order and uses the first installed one (Python: basedpyright, pyright, pylsp), decided after PATH is known; lide also looks in Homebrew's folders (incl. llvm), ~/.cargo/bin, ~/go/bin, ~/.local/bin, ~/.npm-global/bin, ~/.bun/bin, rbenv/asdf shims; a file picked in Settings wins, is refused when relative, not runnable or inside the project (real path), and runs by the picked path (rustup/swiftly proxies need their own name); picking or resetting restarts that server; languages without a grammar get basic regex colors, LSP tokens on top; an empty token answer is asked again at 1/2/4/8 s (sourcekit-lsp sometimes answers [] at first and sends no refresh; cause not known).
- Human chose (2026-12-14): several folders in one window (VS Code multi-root), not one folder per window. Chosen: each folder needs its own trust; one language server per (command, folder); every server restarts when the folder set changes; no open folder may supply a server or PATH entry; the folder list is saved in the first folder's session; with several folders, search and go-to-file paths start with the folder name; Trust Folder trusts the active file's folder.
