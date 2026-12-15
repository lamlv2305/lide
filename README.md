# lide

A code editor for macOS. Native AppKit, nothing else.

[Download](https://github.com/lamlv2305/lide/releases/latest)

## What it is

- **No tracking.** No accounts, no sign-in, no usage data. lide never opens a network connection: there is no networking code in it.
- **No telemetry.** No analytics, no crash reports sent anywhere, no update checks.
- **No dependencies.** No package manager dependencies, no Electron, no web views. tree-sitter (with its grammars) and yyjson are vendored as C source with pinned commits; the rest is Swift and AppKit.
- **Pure IDE.** An editor and nothing else: no AI, no extension store, no cloud. Language servers and ripgrep are programs you install yourself; lide only runs what is already on your Mac.

## Install

Download `lide-<version>-macos.zip` from the [latest release](https://github.com/lamlv2305/lide/releases/latest). It runs on macOS 14 or later, on Apple silicon and Intel.

The app is not signed with an Apple Developer ID, so macOS blocks it the first time. After unzipping:

```sh
xattr -dr com.apple.quarantine lide.app && mv lide.app /Applications/
```

Or open it once, then allow it in System Settings > Privacy & Security > Open Anyway.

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

Besides `PATH`, lide looks in Homebrew's folders, `~/.cargo/bin`, `~/go/bin`, `~/.local/bin` and a few other usual places. A server installed somewhere else can be picked in Settings > Language Servers > Choose… (it must be outside the project folder). Each server row also has the install command and a link to its official guide.

Search needs [ripgrep](https://github.com/BurntSushi/ripgrep) (`brew install ripgrep`). A folder must be trusted before lide starts a language server in it.

The language servers are their own programs: some of them may download things (for example `gopls` fetching Go modules). lide itself does not.

## Build from source

Needs Xcode 16 or later (Swift 6).

```sh
./make-app.sh            # build, install to /Applications and add the lide command to ~/.local/bin
./make-app.sh --dist     # universal build in build/lide.app, nothing installed
swift build && .build/debug/lide --selftest
```

## Third-party code

tree-sitter and its grammars are vendored with pinned commits (MIT, see [ThirdParty/tree-sitter/SOURCES.md](ThirdParty/tree-sitter/SOURCES.md)). File icons come from [material-icon-theme](ThirdParty/material-icon-theme-LICENSE) and [Seti](ThirdParty/seti-NOTICE).
