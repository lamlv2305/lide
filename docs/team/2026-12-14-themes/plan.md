# Plan: themes phase 1 (built-in themes + picker)

Phase 2 (theme files: Zed JSON, Base16 YAML, Helix TOML) gets its own plan after phase 1 ships.

## Approach
- A theme is a `Pal` with a `name`. One list `Style.themes` holds the 14 built-ins (One Dark/Light first, unchanged values).
- New themes are written with ONE small builder that takes the theme's published base colors (bg, fg, a few accents, syntax map)
  and derives the UI-only fields (panel, bar, border, hover, selectedRow, currentLine, selection...) by mixing bg/fg/accent.
  One Dark/One Light keep their full hand-written values. This keeps 12 themes at ~10 lines each instead of ~25.
- Selection: two prefs, `themeDark` and `themeLight` (theme names in UserDefaults). `Style.pal(appearance)` returns the pick for that
  appearance, falling back to One Dark / One Light for an unknown name. A `Style.preview: Pal?` override is used only while the palette
  "Theme" command previews.
- One repaint entry point (`themeChanged()` in main.swift) does the repaint listed in context.md "Gotchas" (painted reset per doc, not whole-doc highlight).
  Settings (own callback, not onChange) and the palette command call it; the appearance observer too. Proven by an offscreen-window self test.
- Picked Pals cached in statics; pal() never reads UserDefaults per resolve.
- Palette preview cleanup through one `onClose(picked:)` fired by every hide path.
- Fix the hardcoded colors that would ignore the theme (Gutter.swift:41-42, Preview.swift:8,22).
- UI: Settings > Appearance gets two NSPopUpButtons (dark list, light list). Command palette gets "Theme…" which opens a sub-list of all
  themes with live preview (new `onSelect` + `onClose(picked:)` hooks in palette show()). Enter saves as the dark or light pick by the theme's `dark` flag.

## Options rejected
- Toggling `window.appearance` to force a repaint: hacky, would break "follow system", and still misses off-screen syntax colors.
- Full hand-written Pal per theme (all ~35 fields): 3x more data for colors the theme authors never published (hover, borders).
- Theme data as bundled JSON resources now: the app has no resource loading for SPM; phase 2 adds a parser anyway, so keep built-ins in Swift.
- A single "theme" pick that locks dark/light: human chose dark+light pair (spec G2).
- View menu theme submenu: not asked; palette + Settings cover it.

## Batches and tasks
One coder, two tasks in order (same files: Style.swift, main.swift).
- t1 Theme model, 14 built-ins, prefs, repaint path, hardcoded color fixes, theme self test. Done checks 1-4, 6 (via --render), part of 5.
- t2 Pickers: Settings popups + palette "Theme" command with live preview/cancel. Done checks 5, 7, 8, 9.

## Done-check coverage
| Check | Task |
|---|---|
| 1 build, 2 selftest, 3 theme selftest | t1 |
| 4 defaults unchanged | t1 (selftest: no pref -> oneDark/oneLight) |
| 5 Dracula repaints all | t1 (repaint path) + t2 (Settings picker) |
| 6 light pick in aqua | t1 (--render with pref set) |
| 7 kept after restart | t1 (UserDefaults) verified in t2 |
| 8 palette preview/escape/enter | t2 |
| 9 pickers filtered | t2 |

## Status board
- [x] t1 theme model + built-ins + repaint - merged deea22c (selftest ok)
- [x] t2 pickers (Settings + palette) - merged da4c822 (selftest ok)
- [x] security-reviewer: skipped for phase 1 (no risk area: no deps, no file/network I/O, only UserDefaults prefs); runs in phase 2 (parses untrusted files)
- [ ] verifier: all phase 1 Done checks PASS
- [ ] reviewer: SHIP
Status: VERIFYING
