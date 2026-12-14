<p align="center">
  <img src="Resources/icon-1024.png" width="128" alt="lide icon">
</p>

<h1 align="center">lide</h1>

<p align="center">A small, fast code editor for macOS. Native AppKit, no Electron, no package manager dependencies.</p>

<p align="center">
  <a href="https://github.com/lamlv2305/lide/releases/latest">Download</a>
</p>

![lide editing a Go project](docs/images/screenshot.png)

## Features

- Opens large files fast: a 100 MB file shows its first screen in about 50 ms on an Apple silicon Mac and streams the rest.
- Syntax colors from tree-sitter for Go, Rust, JavaScript and TypeScript.
- Language servers: go to definition, hover, completion, references, rename, signature help, quick fixes, format, problems list, symbols in the file and in the project.
- Find in files and Replace in Files (ripgrep), go to file by name, command palette.
- Multiple cursors, expand/shrink selection, toggle comment, move/duplicate lines, auto-closed brackets.
- Git change bars in the gutter, with a revert per change.
- Reloads files changed on disk, restores open tabs per folder, recent folders.
- Opens files and folders from Finder, the Dock and drag and drop.

## Install

Download `lide-<version>-macos.zip` from the [latest release](https://github.com/lamlv2305/lide/releases/latest). It runs on macOS 14 or later, on Apple silicon and Intel.

The app is not signed with an Apple Developer ID, so macOS blocks it the first time. After unzipping:

```sh
xattr -dr com.apple.quarantine lide.app && mv lide.app /Applications/
```

Or open it once, then allow it in System Settings > Privacy & Security > Open Anyway.

### Language servers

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

Besides `PATH`, lide looks in Homebrew's folders, `~/.cargo/bin`, `~/go/bin`, `~/.local/bin` and a few other usual places. A server installed somewhere else can be picked in Settings > Language Servers > Choose… (it must be outside the project folder). Each server row also has the install command and a link to its official guide.

### Several folders

File > Add Folder to Workspace… (or right-click in the tree) adds another folder to the window. Each folder is a top row in the tree; search, go to file and git cover all of them. Each folder must be trusted on its own before its language servers start. The folder list is saved with the first folder and comes back when you open it.

To add servers for other file types, or to replace a built-in one, list them in `~/.config/lide/servers.json` (Settings > Language Servers > Edit servers.json). lide reloads the file when you save it.

```json
[
  { "name": "Protobuf", "extensions": ["proto"], "command": "buf", "args": ["lsp", "serve"], "languageId": "proto", "lineComment": "//" },
  { "name": "Kotlin", "extensions": ["kt", "kts"], "command": "kotlin-lsp", "args": ["--stdio"], "languageId": "kotlin", "lineComment": "//" }
]
```

`command` is a name on your `PATH` or a full path. `name`, `args` and `lineComment` are optional. New file types get colors from the server only, since lide has no grammar for them.

Search needs [ripgrep](https://github.com/BurntSushi/ripgrep) (`brew install ripgrep`).

A folder must be trusted before lide starts a language server in it.

### Themes

Pick a dark and a light theme in Settings > Appearance, or with the command palette ("Theme…"). lide uses the one that matches the macOS appearance. The defaults are Dark Modern and Light Modern, VS Code's colors.

To add themes, put files in `~/.config/lide/themes` (Settings > Appearance > Open Themes Folder):

- `.json`: a Zed theme family (`{"themes": [{"name", "appearance", "style"}]}`)
- `.yaml` / `.yml`: a Base16 or Base24 scheme (tinted-theming)
- `.toml`: a Helix theme. `inherits` works only when it names a built-in theme, such as `onedark` or `dracula`.

lide reloads when a file in the folder changes. Colors a file leaves out come from One Dark or One Light. A file that can't be read is skipped, and Settings > Appearance shows why. Files over 1 MB are skipped.

## Build from source

Needs Xcode 16 or later (Swift 6).

```sh
./make-app.sh            # build, install to /Applications and add the lide command to ~/.local/bin
./make-app.sh --dist     # universal build in build/lide.app, nothing installed
swift build && .build/debug/lide --selftest
```

## Releases

Push a tag like `v0.2.0`. The [release workflow](.github/workflows/release.yml) builds the app, runs the self test and publishes the zip with its SHA-256.

## Third-party code

tree-sitter and its grammars are vendored with pinned commits (MIT, see [ThirdParty/tree-sitter/SOURCES.md](ThirdParty/tree-sitter/SOURCES.md)). File icons come from [material-icon-theme](ThirdParty/material-icon-theme-LICENSE) and [Seti](ThirdParty/seti-NOTICE).
