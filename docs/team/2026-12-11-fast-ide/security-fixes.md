# Security fix plan (from security-reviewer 2026-12-11 22:35)
HIGH-1 Untrusted project starts LSP servers (rust-analyzer build.rs/proc macros, tsserver loads project node_modules/typescript, go toolchain download).
 Fix: Zed-like "restricted mode". Per-root trust persisted in UserDefaults (resolved absolute path). Untrusted root: no server spawned, status "Restricted", one-click "Trust this folder" (status bar item + command palette "Trust Workspace"), then servers start. Headless CLI flags (--lsp-check, --ui-check, --render) are user-invoked => trusted for that run only, not persisted. All servers get env GOTOOLCHAIN=local. Tree-sitter highlighting stays on (no code exec).
MED-1 PATH: keep only absolute entries, drop dirs inside the project root, for lookup and child env (LSP + rg).
MED-2 Open: resolve symlink, require regular file (fstat on handle), cap bytes at maxFile.
MED-3 Read error -> doc read-only + alert (like invalid UTF-8), never editable partial.
MED-4 git: skip git status/show when repo-local config defines filter.* ; add --ignore-submodules=all.
LOW fixed: LSP framing bounds (0 <= len <= 64 MB, bad header -> restart), decodeTokens bounds/overflow; save checks mtime+size vs open (ask before overwrite), writes through resolved path keeping permissions; verify-thirdparty exact match + Queries.generated.swift in SHA256SUMS; fixed /tmp debug paths -> NSTemporaryDirectory; make-app.sh --options runtime; .claude/ already ignored (t6c).
LOW accepted: full env passed to servers/rg/git (normal for editors; user's own vars).
Polish (same batch): hover popover renders markdown-lite (strip fences, code in mono, --- as divider).

## Tasks
- s1 spine coder: Editor.swift (+EditorUI.swift, UI/Popovers.swift): MED-2, MED-3, save mtime/perms/symlink, hover markdown.
- s2 LSP coder (t3): LSP.swift, LSPTypes.swift, Search.swift (PATH only), Git.swift, Highlight.swift (decodeTokens only), scripts/verify-thirdparty.sh + vendor script (SUMS incl. Queries): HIGH-1 core (trust store + gate + GOTOOLCHAIN + status .restricted + API `LSPHub.isTrusted(_ root: URL) -> Bool`, `LSPHub.trust(_ root: URL)`, `LSPHub.trustForThisRun(_ root: URL)`), MED-1, MED-4, LSP/decode bounds, script fixes. Selftests for each.
- s3 UI coder (after s2 merge): main.swift, Render.swift, UI/Chrome.swift, UI/StatusBar.swift, make-app.sh: trust UI (status item + palette command + alert-free), CLI flags call trustForThisRun, /tmp paths, hardened runtime.
