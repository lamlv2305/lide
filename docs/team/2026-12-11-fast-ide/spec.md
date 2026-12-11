# lide: fast IDE (spec)

Approved by: human delegated approval to leader (2026-12-11 chat: "you build this one yourself").
Deadline: 2026-12-12 10:00 GMT+7.

## Why
lide works but is plain and slows down on big files. Goal: a beautiful, fast native editor. Not VS Code:
no plugin marketplace, no web tech, few features done very fast.

## Goals
1. **Fast core**: big files open at once (streaming), heavy work (parse, highlight, search, LSP I/O) off the main thread, in parallel where it helps.
2. **Tree-sitter highlighting** for Go, Rust, JavaScript, TypeScript/TSX. Vendored C source, pinned and sha256-checked, built by SwiftPM. Only the visible range is queried. Incremental reparse on edit.
3. **Built-in language packs**: one `LanguagePack` abstraction (extensions, grammar, queries, LSP command, indent rules). All packs compiled in and managed by us. No loading of outside code, no downloads at runtime.
4. **LSP from PATH only** (gopls, rust-analyzer, typescript-language-server). Features: semantic tokens on top of tree-sitter, diagnostics (underline + gutter + status count), go-to-definition (Cmd-click / F12), hover (popover), completion (popup). Missing server -> status bar says "<server> not found", editor still works.
5. **Zed-like UI**: One Dark theme (+ One Light following system), clean title bar, project panel, tabs, status bar, command palette (Shift-Cmd-P), file finder (Cmd-P), in-buffer find bar. Smooth, quiet, little chrome.
6. **App icon**: designed by us, in the .app bundle (make-app.sh).

## Non-goals
- Third-party extensions, extension marketplace, auto-download of LSP servers or grammars.
- Debugger, terminal, git UI beyond what exists, settings UI, multi-cursor, minimap.
- Windows/Linux.

## Limits
- No SwiftPM package dependencies. Third-party code only as vendored source in `ThirdParty/` with LICENSE, source URL, tag and sha256 recorded.
- macOS 14+, AppKit, Swift 6 toolchain (language mode 5 as now).
- Size thresholds (leader pick): file > 8 MB = "large mode" (no tree-sitter, no LSP, plain text, still streams); file > 512 MB = refuse with message.

## Performance targets (leader pick)
- 100 MB / ~1.5M-line file: first screen shown < 300 ms, UI never blocked > 50 ms while rest loads.
- 50k-line Go file: keystroke -> repaint p95 < 16 ms (incremental parse + visible-range highlight).
- Open 2 MB TS file: tree-sitter colors on first screen < 100 ms after open.
- Project search over 10k files uses all cores and streams results.

## Verification limits
- Only gopls is installed. Rust and TS LSP are built but proven only by unit tests + graceful "not found"; report lists them as unverified end to end. Do not install servers.
- No GUI spam: benches and checks are headless. Coders never launch the app. Verifier launches it once, kills by PID.

## Done checks (verifier runs these; commands in context.md)
1. `swift build -c release` -> exit 0, no new warnings in our files.
2. `.build/release/lide --selftest` -> prints "selftest ok", exit 0 (covers tree-sitter parse + highlight captures for go/rust/js/ts/tsx, language pack lookup by extension, LSP framing, indent).
3. `.build/release/lide --bench-open <100MB file> --png <out.png>` -> PNG not blank; "first-chunk block ms" < 300 (first screen shown, includes first layout+draw) and "max stall after first chunk ms" < 50 (UI never blocked while the rest loads).
4. `.build/release/lide --bench-edit <50k-line .go>` (each step includes layout + display of visible rect) -> prints p95 keystroke ms < 16.
5. `.build/release/lide --lsp-check <file.go>` with gopls on PATH -> prints OK for: semanticTokens, diagnostics (on a file with a planted error), definition, hover, completion.
6. `LIDE_LSP_PATH=/usr/bin:/bin .build/release/lide --lsp-check x.rs` -> prints "rust-analyzer not found", exit 0 (graceful). `LIDE_LSP_PATH` replaces the whole server search path (no login shell, no Homebrew dirs).
7. `scripts/verify-thirdparty.sh` (offline) -> fails on any compiled .c/.h not listed; sha256 of every vendored file matches `ThirdParty/tree-sitter/SHA256SUMS`; `ThirdParty/tree-sitter/SOURCES.md` lists repo, tag and tag commit SHA for each; exit 0.
8. `./make-app.sh` -> build/lide.app exists with `Contents/Resources/AppIcon.icns` and Info.plist `CFBundleIconFile`.
9. Launch app on this repo (one launch, kill by PID after): screenshot shows One Dark UI, project panel, tabs, status bar; open a .go file -> colored; Cmd-P and Shift-Cmd-P open palettes. (Ask human before many launches.)
10. `rg -n "URLSession|curl|dlopen|NSBundle\(path" Sources` -> no runtime download or dynamic code load.
11. `.build/release/lide --render <dir> <fixture go project with planted error>` -> PNG shows Zed-style window, colored Go, squiggle under the error, status bar error count 1.
12. `.build/release/lide --ui-check <fixture go project>/main.go` (headless, through EditorArea) -> prints "definition: OK", "hover: OK", "completion: OK", "diagnostics: OK".
