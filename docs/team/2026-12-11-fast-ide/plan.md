# Plan: lide fast IDE
Spec: spec.md. Brief: context.md. Size L, run as 3 batches, every merge leaves a buildable app.

## Approach
- Split by FILE OWNERSHIP, not by feature. Editor.swift, main.swift, Gutter.swift, Indent.swift, Highlight.swift are touched by almost every feature -> one "spine" coder owns them and works in order (t1 -> t5 -> t6), reused via SendMessage.
- Side tracks work only in new or disjoint files, in parallel with the spine: vendor + tree-sitter wrapper (t2), LSP protocol (t3, LSP.swift only), design: icon + standalone Zed-style views (t4).
- Measure first: t1 builds headless benches and records baseline before optimizing.
- Highlight = tree-sitter (instant, visible range, incremental) + LSP semantic tokens layered on top. Colors via layout-manager temporary attributes.
- Language packs: one compiled-in `LanguagePack` table (go, rust, js, jsx, ts, tsx + regex md/json/yaml). No runtime loading.
- LSP from PATH only; `LIDE_LSP_PATH` override for tests.

## Options rejected
- SwiftTreeSitter / any SwiftPM dep: user wants managed supply chain; a ~300-line C wrapper is enough.
- TextKit 2 / custom text view rewrite: too big for the deadline; TextKit 1 non-contiguous layout first, relax target in decisions.md if it falls short.
- Regex-only highlighting: user chose tree-sitter.
- Downloading LSP servers: user chose PATH only.
- Shipping .scm queries as SwiftPM resources: make-app.sh copies only the binary; queries are embedded as generated Swift strings instead.

## Batches
- B1 (parallel): t1 spine perf | t2 vendor + wrapper | t3 LSP protocol | t4 icon + UI views
- B2: t5 spine: language packs + tree-sitter + new LSP API wiring (needs all of B1 merged)
- B3: t6 spine: Zed chrome + LSP UI wiring (needs t4, t5 merged)
- Then: security-reviewer -> verifier -> reviewer.

## Time boxes (GMT+7) and cut rule
- B1 merged by 23:30; B2 merged by 03:30; B3 merged by 07:00; security + verify + review 07:00-09:30; report by 09:45.
- When a box runs out: merge whatever builds and passes selftest, move the rest to "open items".
- A dropped feature makes --ui-check print "<x>: SKIPPED (cut)"; verifier accepts SKIPPED only if listed in open items.
- t6 drop order if late: completion popup -> hover popover -> find-bar restyle (keep diagnostics, definition, palettes, chrome).

## Done check coverage
| Check | Task |
|---|---|
| 1 build | all |
| 2 selftest | t2 (wrapper test fn), t3 (framing), t5 (wired into selfTest) |
| 3 bench-open | t1 |
| 4 bench-edit | t1 (bench), t5 (incremental parse keeps it < 16 ms) |
| 5 lsp-check gopls | t3 |
| 6 not-found graceful | t3 |
| 7 verify-thirdparty | t2 |
| 8 app icon | t4 |
| 9 UI screenshot | t4 (views), t6 (wiring) |
| 10 no downloads | all (rule in brief) |
| 11 render with diagnostics | t6 |
| 12 ui-check | t6 |

## Status board
- [x] t1 spine perf + benches - merged 4f759bd
- [x] t2 vendor tree-sitter + wrapper - merged 0ba1fca
- [x] t3 LSP protocol features - merged 44870a7
- [x] t4 app icon + Zed UI views - merged 1869a72
- [x] t5 language packs + tree-sitter wiring - merged b9f284d
- [x] t7 fast project search + file index - merged 0218cf4
- [x] t6a editor area: tabs, find bar, LSP UI - merged c529569
- [x] t6b window chrome + palettes + render - merged fd19788
- [x] t6c wire status/commands/ui-check - merged 38e617a
- [x] s2 trust gate + PATH + git + bounds - merged
- [x] s1 open/save safety + hover markdown - merged ee65f34
- [x] s1b/s3 trust wiring + UI - merged f6575d5
- [x] s4/s4b/s5/s3b re-check fixes - merged
- [x] security-reviewer: no open critical/high (re-check: all fixed; new MED git filter fixed in s4/s4b)
- [x] verifier: 11/12 PASS at 0f45e07; check 9 PARTIAL (live screenshot black: Screen Recording permission; --render PNGs cover UI) -> open item for human
- [x] t9 render hardening + warnings (verifier findings) - merged dc68f26
- [x] r1/r2/r3 reviewer fixes - merged 90cdf2a
- [x] reviewer: SHIP (re-review at 0f8d401); nits A/C/D fixed in r4 - merged 72390fd
- [x] r5 find & replace restored, r6 dead code removed - merged e539cb3
- [x] verifier round 2 at 5e8cddb: checks 1-8,10-12 PASS, 9 PARTIAL; --search-check PASS; --edit-check found gutter bug -> r8 fixed (root cause: clip scrolled before ruler inset), r10 trust for run, r11 check fix -> edit-check ok at 35faf22
- [x] security delta re-check: no crit/high/med; lows fixed in r8 (replaceAll off main), r9 (trust depth)
- [x] r12 anchored regex replace, r13 alert text, r7 reverted - merged; reviewer SHIP at 5efc675
Status: DONE except Done check 9 (live screenshot needs Screen Recording permission; human to look once)
- [x] 2026-12-13: zero-length regex replace (^ -> "> "), large-file Find Next no longer matches ^ at the window cut; build/lide.app rebuilt
- [x] 2026-12-13: merged main 4755920 (ported onto branch): sidebar Settings with indent rows + Language Servers page, word wrap, yaml-language-server, Tab/Shift-Tab block indent, gutter clip
- [x] 2026-12-13: Rust/TS LSP verified end to end; flaky find-bar font crash fixed; CRLF kept on Enter/paste; clickable status bar; 100 MB streaming stalls 3-6 ms (gutter sized at open)
- [x] 2026-12-13: Mac app (Finder/Dock/window drops, /Applications + lide command); toggle comment, move/duplicate lines, auto-closed pairs, bracket match; reload on disk change, per-folder session, recent folders; references, rename, symbols, format (+ on save), problems + F8, signature help
- [x] 2026-12-13: multiple cursors (Cmd-D, Shift-Cmd-L), expand/shrink selection (tree-sitter), trim + final newline on save, revert git change from the gutter, quick fixes (Cmd-., applyEdit), project symbols (Cmd-T), Replace in Files (Opt-Enter)
Open items: Replace All ~0.5 s on thousands of matches (accepted); save drops owner/ACL/xattr (accepted); TypeScript 7 native LSP (tsc --lsp) not supported; large files (> 8 MB) do not reload on disk change; bracket match does not skip strings/comments; multiple cursors only edit by typing/delete/Enter/paste (no per-caret arrow moves); Cmd-T took the shortcut from View > Font…; live window, Settings, status bar menus, drops, the new popups, the gutter revert menu and Opt-Enter in Find in Files not yet seen by a human.
