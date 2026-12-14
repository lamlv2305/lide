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
