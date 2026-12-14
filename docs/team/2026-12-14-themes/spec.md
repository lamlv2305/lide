# Multiple color themes

Status: APPROVED by human 2026-12-14
Size: L, split into 2 phases. Each phase is built, verified and reviewed on its own.

## Why
lide has one fixed pair of colors: One Dark / One Light, picked from the macOS light/dark mode.
The user wants to choose from common themes and load theme files shared by other editors.

## Goals
Phase 1: built-in themes and picker
- G1. Built-in themes: One Dark, One Light (the current ones, unchanged), Dracula, Solarized Dark, Solarized Light,
  GitHub Dark, GitHub Light, Tokyo Night, Gruvbox Dark, Gruvbox Light, Catppuccin Mocha, Catppuccin Latte, Nord, Monokai.
  Each one is tagged dark or light. Colors come from the theme's published palette.
- G2. The user picks one dark theme and one light theme. lide keeps following the macOS appearance and uses
  the dark or light pick to match. Defaults: One Dark / One Light, so nothing changes until the user picks.
- G3. The picks are saved and restored after a restart.
- G4. Settings > Appearance has two pickers ("Dark theme", "Light theme"). A dark picker lists only dark themes, and the light one only light themes.
- G5. The command palette has a "Theme" command. It lists the themes. Moving the selection previews that theme live.
  Enter keeps it (as the dark or light pick, by the theme's type). Escape restores the theme from before.
- G6. A theme change repaints everything at once, without a restart: editor text, syntax colors, gutter, tabs,
  status bar, file tree, find bar, palette, popovers.

Phase 2: theme files
- G7. lide loads theme files from `~/.config/lide/themes/`:
  - `.json`: Zed theme family format (`themes: [{name, appearance, style: {...}}]`). One file can hold several themes.
  - `.yaml` / `.yml`: Base16 or Base24 scheme (tinted-theming: `palette: base00..base0F`, or the older flat `base00: "..."`
    keys). The dark/light type comes from the `variant` field, or else from the background brightness.
  - `.toml`: Helix theme format (scopes such as `"ui.background"`, `keyword`, an optional `[palette]` table, and `inherits` only to a built-in theme name it knows, else ignored).
- G8. Loaded themes show in both pickers and in the palette command, next to the built-in ones.
- G9. lide reloads when a file in the themes folder is added, changed or removed (the same as servers.json does).
- G10. Missing keys fall back to the matching built-in theme (One Dark or One Light), so a partial theme still works.
- G11. A file that fails to parse is skipped. The error shows the file name and reason (where servers.json errors show today). lide never crashes on a bad file.
- G12. Settings > Appearance has "Open themes folder". The README gets a short "Themes" section.

## Non-goals
- No VS Code theme format (its TextMate scopes map poorly onto tree-sitter captures).
- No new lide-only theme format, no theme editor, no download of themes from the internet.
- No change to fonts, sizes or spacing. No per-language colors. Icon themes stay as they are.
- No new package dependencies. The YAML and TOML readers only cover what these theme formats use, and are hand-written.

## Limits
- macOS 14+, Swift 6.1 toolchain, AppKit only, no SPM dependencies (README promise).
- Theme switch and startup must not get slower in a way you can feel: loading the themes folder happens once and on change, not per draw.
- Existing self tests keep passing. One Dark / One Light colors stay byte-for-byte the same.
- Exception (human, 2026-12-14): the gutter (line numbers, git bars) now uses theme colors for every theme, so One Dark / One Light gutters change slightly.

## Done checks
Phase 1
1. `swift build -c release 2>&1 | tail -5` -> builds, no errors.
2. `.build/release/lide --selftest` -> exits 0, prints all "selftest ok" lines, plus a theme selftest line.
3. Theme selftest checks: 14 built-in themes, unique names, correct dark/light tag on each (dark tag = background luminance < 0.2),
   body text vs background contrast >= 4.5:1 on each theme, except themes whose PUBLISHED body color is lower (e.g. Solarized Light 4.13:1):
   those keep the published color and are listed by name in the test (human delegated the choice; leader chose to keep published colors 2026-12-14). One Dark/One Light equal to the old values (all fields).
4. Fresh settings (no saved pick) -> app opens with One Dark in dark mode, One Light in light mode (same as today).
5. Settings > Appearance: pick "Dracula" as the dark theme while macOS is dark -> editor, gutter, tabs, status bar, tree
   change to Dracula at once. A screenshot shows Dracula background #282a36.
6. Switch macOS to light mode (or set window appearance to aqua) with "Solarized Light" picked -> the light pick shows (bg #fdf6e3).
7. Quit and reopen -> both picks are kept.
8. Command palette > "Theme": arrow through the list -> colors preview live. Escape -> the theme from before comes back. Enter -> the pick is saved.
9. The dark picker lists no light themes, and the light picker lists no dark themes.

Phase 2
10. Copy a Zed theme JSON (e.g. a theme from zed-industries/zed `assets/themes`) into `~/.config/lide/themes/` -> it shows in the
    picker without a restart. Picking it repaints with its `editor.background` color.
11. Same for a Base16 YAML scheme (e.g. tinted-theming `base16/gruvbox-dark-hard.yaml`) and a Helix TOML theme (e.g. helix `runtime/themes/onedark.toml`).
12. Selftest parses a fixture of each format (embedded strings) and checks named colors: background, text, keyword, string, comment.
13. A broken file (`{ not json`, bad TOML) -> lide keeps running, the theme is not listed, and an error names the file.
14. Deleting a picked theme file -> lide falls back to the default for that mode (One Dark / One Light), no crash.
15. `rg -n "dependencies" Package.swift` -> still no package dependencies.
