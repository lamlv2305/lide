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
