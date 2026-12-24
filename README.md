# lide

A code editor for macOS. Native AppKit, nothing else.

[Download](https://github.com/lamlv2305/lide/releases/latest)

## What it is

- **No tracking.** No accounts, no sign-in, no usage data. lide never opens a network connection: there is no networking code in it.
- **No telemetry.** No analytics, no crash reports sent anywhere, no update checks.
- **No dependencies.** No package manager dependencies, no Electron, no web views. tree-sitter (with its grammars) and yyjson are vendored as C source with pinned commits; the rest is Swift and AppKit.
- **Just an editor.** No AI, no extension store, no cloud. Language servers and ripgrep are programs you install yourself; lide only runs what is already on your Mac.

## Install

Download `lide-<version>-macos.zip` from the [latest release](https://github.com/lamlv2305/lide/releases/latest). It runs on macOS 14 or later, on Apple silicon and Intel.

The app is not signed with an Apple Developer ID, so macOS blocks it the first time. After unzipping:

```sh
xattr -dr com.apple.quarantine lide.app && mv lide.app /Applications/
```

Or open it once, then allow it in System Settings > Privacy & Security > Open Anyway.

## Editing

| Action | Shortcut |
|---|---|
| Go to File | Cmd P |
| Command Palette | Cmd Shift P |
| Find in Files / Replace in Files | Cmd Shift F / Cmd Shift H |
| Go to Symbol in File / in Project | Cmd Shift O / Cmd T |
| Find References | Shift F12 |
| Rename Symbol | F2 |
| Quick Fix: the server's fixes and refactors at the caret | Cmd . |
| Add Next Occurrence | Cmd D |

**Several folders** can be open in one window: File > Add Folder to Workspace….

### Format on save

With Settings > Editor > Format on save on, saving a file formats it. A project with a [Biome](https://biomejs.dev) config (`biome.json`) or a [Ruff](https://docs.astral.sh/ruff/) config (`ruff.toml`, or `[tool.ruff]` in `pyproject.toml`) goes through that tool, which also applies its safe fixes. Other files use the language server's formatting. lide only runs the copy of Biome or Ruff installed on your Mac (`brew install biome ruff`), never one inside the project, and shows a note in the status bar when the project needs one that is missing.

### Coming in the next release

These are on the main branch, but not in v0.6.0. To use them now, [build from source](#build-from-source).

- **Go Back / Go Forward** (Ctrl - / Ctrl Shift -) return to where you were before go to definition, find references, a search result, go to line or F8.
- **Folding**: arrows in the gutter, or View > Fold (Opt Cmd [), Unfold (Opt Cmd ]), Fold All, Unfold All. Regions follow the indentation, like VS Code without a server.
- **Split Editor** (Cmd \\) shows the current file on the right too. Switch tabs on the left to see two files side by side, or edit one file in two places. Press it again on the file shown at right to close the split.
- **Fill a Go struct**: with the caret inside an empty struct literal such as `User{}`, Quick Fix lists "Fill User", which fills every field.
- **The name under the caret** is boxed everywhere in the file, when the language server supports it.
- **Git**: View > Inline Git Blame shows who last changed the caret's line, and when. Edit > Show Changes opens the file's diff against git in a tab.
- **Inlay hints** (parameter names, variable types, constant values): View > Inlay Hints, off by default. `gopls` works as it is; other servers need their own setting, for example `includeInlayParameterNameHints` for `typescript-language-server` in `typescript.json` (see [Server settings](#server-settings)).

## Color themes

The default themes are Dark Modern and Light Modern. To add your own, put Zed (`.json`), Base16 (`.yaml`) or Helix (`.toml`) theme files in `~/.config/lide/themes`, then pick one in Settings > Appearance.

## Language servers

lide uses the servers already on your `PATH`; it does not download anything. Install the ones you need:

| Language | Server |
|---|---|
| Go | `go install golang.org/x/tools/gopls@latest` |
| Rust | `rustup component add rust-analyzer` |
| JavaScript, TypeScript | `npm install -g typescript typescript-language-server` |
| YAML | `npm install -g yaml-language-server` |
| Swift | `sourcekit-lsp`, comes with Xcode |
| C, C++ | `clangd`, comes with Xcode's command line tools, or `brew install llvm` |
| Python | `brew install basedpyright` (or pyright, or `pip install python-lsp-server`) |
| Solidity | `npm install @nomicfoundation/solidity-language-server -g` |
| Java | `brew install jdtls` |
| Lua | `brew install lua-language-server` |
| Ruby | `gem install ruby-lsp` |
| Zig | `zls`, see zigtools.org/zls/install (its version must match your Zig) |
| Bash | `npm i -g bash-language-server` |

All of these languages have colors without a server. So do JSON, Markdown and diff files.

Besides `PATH`, lide looks in Homebrew's folders, `~/.cargo/bin`, `~/go/bin`, `~/.local/bin` and a few other usual places. A server installed somewhere else can be picked in Settings > Language Servers > Choose… (it must be outside the project folder). Each server row also has the install command and a link to its official guide.

Search needs [ripgrep](https://github.com/BurntSushi/ripgrep) (`brew install ripgrep`). A folder must be trusted before lide starts a language server in it.

The language servers are their own programs: some of them may download things (for example `gopls` fetching Go modules). lide itself does not.

### Add a server for another language

Any language server can be added in `~/.config/lide/servers.json` (Settings > Language Servers has a button that opens it). For example, Protobuf with [buf](https://buf.build) (`brew install bufbuild/buf/buf`):

```json
[
  {
    "name": "Protobuf",
    "extensions": ["proto"],
    "command": "buf",
    "args": ["lsp", "serve"],
    "languageId": "proto",
    "lineComment": "//"
  }
]
```

`.proto` files then get colors, errors, hover, completion, go to definition and formatting from buf. An entry for an extension lide already knows replaces the built-in server. Saving the file from lide applies it at once.

### Server settings

Settings for a server go in `~/.config/lide/lsp/<language>.json`, for example `go.json` or `swift.json`. The Settings button on each server row opens the file. lide sends it to the server as its settings, so the keys are the server's own.

lide ships defaults only for `gopls`: it runs [staticcheck](https://staticcheck.dev), with the same checks the staticcheck command has on by default. To turn that off, put this in `go.json`:

```json
{ "staticcheck": false }
```

## Build from source

Needs Xcode 16 or later (Swift 6).

```sh
./make-app.sh            # build, install to /Applications and add the lide command to ~/.local/bin
./make-app.sh --dist     # universal build in build/lide.app, nothing installed
swift build && .build/debug/lide --selftest
```

## Third-party code

tree-sitter and its grammars are vendored with pinned commits (MIT, see [ThirdParty/tree-sitter/SOURCES.md](ThirdParty/tree-sitter/SOURCES.md)). File icons come from [material-icon-theme](ThirdParty/material-icon-theme-LICENSE) and [Seti](ThirdParty/seti-NOTICE).
