#!/usr/bin/env bash
# Vendors tree-sitter core + grammars into ThirdParty/tree-sitter. Run once (needs network + git).
# Build and verify-thirdparty.sh are offline. Every clone must match the pinned commit SHA.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/ThirdParty/tree-sitter"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT

# owner/repo tag commit-sha (tags dereferenced; cross-checked with gh api repos/<owner>/<repo>/git/ref/tags/<tag>)
PINS="
tree-sitter/tree-sitter v0.27.2 3fb7be49145acfb07e33b61ed5689e2b6771b2e9
tree-sitter/tree-sitter-go v0.25.0 1547678a9da59885853f5f5cc8a99cc203fa2e2c
tree-sitter/tree-sitter-rust v0.24.2 77a3747266f4d621d0757825e6b11edcbf991ca5
tree-sitter/tree-sitter-javascript v0.25.0 44c892e0be055ac465d5eeddae6d3e194424e7de
tree-sitter/tree-sitter-typescript v0.23.2 f975a621f4e7f532fe322e13c4f79495e0a7b2e7
tree-sitter/tree-sitter-python v0.25.0 293fdc02038ee2bf0e2e206711b69c90ac0d413f
tree-sitter/tree-sitter-json v0.24.8 ee35a6ebefcef0c5c416c0d1ccec7370cfca5a24
tree-sitter/tree-sitter-bash v0.25.1 a06c2e4415e9bc0346c6b86d401879ffb44058f7
tree-sitter/tree-sitter-java v0.23.5 94703d5a6bed02b98e438d7cad1136c01a60ba2c
tree-sitter/tree-sitter-ruby v0.23.1 71bd32fb7607035768799732addba884a37a6210
tree-sitter-grammars/tree-sitter-yaml v0.7.2 7708026449bed86239b1cd5bce6e3c34dbca6415
tree-sitter-grammars/tree-sitter-lua v0.5.0 10fe0054734eec83049514ea2e718b2a56acd0c9
tree-sitter-grammars/tree-sitter-zig v1.1.2 b670c8df85a1568f498aa5c8cae42f51a90473c0
alex-pinkus/tree-sitter-swift 0.7.4-with-generated-files 82bb3a533e0801fd2bbaa11dc49676e10bf41948
JoranHonig/tree-sitter-solidity v1.2.13 4e938a46c7030dd001bc99e1ac0f0c750ac98254
"

echo "$PINS" | while read -r full tag sha; do
  [ -z "$full" ] && continue
  repo="${full#*/}"
  git clone -q --depth 1 --branch "$tag" "https://github.com/$full.git" "$SCRATCH/$repo"
  got="$(git -C "$SCRATCH/$repo" rev-parse HEAD)"
  [ "$got" = "$sha" ] || { echo "SHA mismatch for $repo $tag: $got != $sha" >&2; exit 1; }
  git -C "$SCRATCH/$repo" log -1 --format=%cs > "$SCRATCH/$repo.date"
done

rm -rf "$OUT"
mkdir -p "$OUT"

cp_files() { # src_dir dest_dir files...
  local s="$1" d="$2"; shift 2
  for f in "$@"; do mkdir -p "$d/$(dirname "$f")"; cp "$s/$f" "$d/$f"; done
}

# core: all of lib/src except wasm-stdlib; lib.c is the only compiled file
C="$SCRATCH/tree-sitter"
mkdir -p "$OUT/core/src" "$OUT/core/include/tree_sitter"
(cd "$C/lib/src" && find . -type f \( -name '*.c' -o -name '*.h' \) -not -path './wasm-stdlib*' | while read -r f; do mkdir -p "$OUT/core/src/$(dirname "$f")"; cp "$f" "$OUT/core/src/$f"; done)
cp "$C/lib/include/tree_sitter/api.h" "$OUT/core/include/tree_sitter/api.h"
cp "$C/LICENSE" "$OUT/core/LICENSE"

grammar() { # name repo srcdir(in repo) [extra files...]
  local name="$1" repo="$2" sd="$3"; shift 3
  local R="$SCRATCH/$repo" D="$OUT/$name"
  mkdir -p "$D"
  cp_files "$R" "$D" "$sd/parser.c" "$sd/tree_sitter/parser.h" "$sd/tree_sitter/alloc.h" "$sd/tree_sitter/array.h" "$@"
  cp "$(ls "$R"/LICENSE* | head -1)" "$OUT/$name/LICENSE" # some repos use LICENSE.md
}
header() { # path fn target
  mkdir -p "$(dirname "$1")"
  printf '#ifndef %s_H\n#define %s_H\n#include <tree_sitter/api.h>\n#ifdef __cplusplus\nextern "C" {\n#endif\nconst TSLanguage *%s(void);\n#ifdef __cplusplus\n}\n#endif\n#endif\n' "$3" "$3" "$2" > "$1"
}

grammar go tree-sitter-go src queries/highlights.scm
header "$OUT/go/include/TreeSitterGo.h" tree_sitter_go TS_GO
grammar rust tree-sitter-rust src src/scanner.c queries/highlights.scm
header "$OUT/rust/include/TreeSitterRust.h" tree_sitter_rust TS_RUST
grammar javascript tree-sitter-javascript src src/scanner.c queries/highlights.scm queries/highlights-jsx.scm
header "$OUT/javascript/include/TreeSitterJavaScript.h" tree_sitter_javascript TS_JS
grammar python tree-sitter-python src src/scanner.c queries/highlights.scm
header "$OUT/python/include/TreeSitterPython.h" tree_sitter_python TS_PYTHON
grammar json tree-sitter-json src queries/highlights.scm
header "$OUT/json/include/TreeSitterJSON.h" tree_sitter_json TS_JSON
grammar bash tree-sitter-bash src src/scanner.c queries/highlights.scm
header "$OUT/bash/include/TreeSitterBash.h" tree_sitter_bash TS_BASH
grammar java tree-sitter-java src queries/highlights.scm
header "$OUT/java/include/TreeSitterJava.h" tree_sitter_java TS_JAVA
grammar ruby tree-sitter-ruby src src/scanner.c queries/highlights.scm
header "$OUT/ruby/include/TreeSitterRuby.h" tree_sitter_ruby TS_RUBY
grammar yaml tree-sitter-yaml src src/scanner.c src/schema.core.c queries/highlights.scm
header "$OUT/yaml/include/TreeSitterYAML.h" tree_sitter_yaml TS_YAML
grammar lua tree-sitter-lua src src/scanner.c queries/highlights.scm
header "$OUT/lua/include/TreeSitterLua.h" tree_sitter_lua TS_LUA
grammar zig tree-sitter-zig src queries/highlights.scm
header "$OUT/zig/include/TreeSitterZig.h" tree_sitter_zig TS_ZIG
grammar swift tree-sitter-swift src src/scanner.c queries/highlights.scm
header "$OUT/swift/include/TreeSitterSwift.h" tree_sitter_swift TS_SWIFT
grammar solidity tree-sitter-solidity src queries/highlights.scm
header "$OUT/solidity/include/TreeSitterSolidity.h" tree_sitter_solidity TS_SOLIDITY

# typescript repo: two grammars share common/scanner.h; keep the repo layout for "../../common/scanner.h"
T="$SCRATCH/tree-sitter-typescript"
for g in typescript tsx; do
  mkdir -p "$OUT/typescript/$g/src/tree_sitter"
  for f in parser.c scanner.c tree_sitter/parser.h tree_sitter/alloc.h tree_sitter/array.h; do cp "$T/$g/src/$f" "$OUT/typescript/$g/src/$f"; done
done
mkdir -p "$OUT/typescript/common" "$OUT/typescript/queries"
cp "$T/common/scanner.h" "$OUT/typescript/common/scanner.h"
cp "$T/queries/highlights.scm" "$OUT/typescript/queries/highlights.scm"
cp "$T/LICENSE" "$OUT/typescript/LICENSE"
header "$OUT/typescript/typescript/include/TreeSitterTypeScript.h" tree_sitter_typescript TS_TYPESCRIPT
header "$OUT/typescript/tsx/include/TreeSitterTSX.h" tree_sitter_tsx TS_TSX

# SOURCES.md
{
  echo "# tree-sitter vendored sources"
  echo
  echo "Generated by scripts/vendor-tree-sitter.sh. Do not edit by hand."
  echo "Each commit SHA was checked after clone and cross-checked against"
  echo "\`gh api repos/<owner>/<repo>/git/ref/tags/<tag>\` (annotated tags dereferenced) and the GitHub release page."
  echo "Include headers (TreeSitter*.h) are written by the script, not downloaded."
  echo
  echo "| repo | tag | commit | commit date | license |"
  echo "|---|---|---|---|---|"
  echo "$PINS" | while read -r full tag sha; do
    [ -z "$full" ] && continue
    echo "| $full | $tag | $sha | $(cat "$SCRATCH/${full#*/}.date") | MIT |" # every pin is MIT: check LICENSE when adding one
  done
} > "$OUT/SOURCES.md"

# Queries.generated.swift (deterministic: fixed order, raw strings)
Q="$ROOT/Sources/lide/Queries.generated.swift"
emit() { # name file...
  local n="$1"; shift
  printf 'let %s = #"""\n' "$n"
  for f in "$@"; do
    cat "$f"
    [ -n "$(tail -c1 "$f")" ] && echo
  done
  printf '"""#\n\n'
}
{
  echo "// Generated by scripts/vendor-tree-sitter.sh. Do not edit."
  echo
  emit tsQueryGo "$OUT/go/queries/highlights.scm"
  emit tsQueryRust "$OUT/rust/queries/highlights.scm"
  emit tsQueryJavaScript "$OUT/javascript/queries/highlights.scm"
  emit tsQueryJSX "$OUT/javascript/queries/highlights.scm" "$OUT/javascript/queries/highlights-jsx.scm"
  emit tsQueryTypeScript "$OUT/typescript/queries/highlights.scm" "$OUT/javascript/queries/highlights.scm"
  emit tsQueryTSX "$OUT/typescript/queries/highlights.scm" "$OUT/javascript/queries/highlights-jsx.scm" "$OUT/javascript/queries/highlights.scm"
  emit tsQueryPython "$OUT/python/queries/highlights.scm"
  emit tsQueryJSON "$OUT/json/queries/highlights.scm"
  emit tsQueryBash "$OUT/bash/queries/highlights.scm"
  emit tsQueryJava "$OUT/java/queries/highlights.scm"
  emit tsQueryRuby "$OUT/ruby/queries/highlights.scm"
  emit tsQueryYAML "$OUT/yaml/queries/highlights.scm"
  emit tsQueryLua "$OUT/lua/queries/highlights.scm"
  emit tsQueryZig "$OUT/zig/queries/highlights.scm"
  emit tsQuerySwift "$OUT/swift/queries/highlights.scm"
  # v1.2.13 ends a group with a bare "." anchor, which tree-sitter 0.27 rejects: drop that anchor
  sed 's/((expression(identifier)) @type \.)/((expression (identifier)) @type)/' "$OUT/solidity/queries/highlights.scm" > "$SCRATCH/solidity-highlights.scm"
  grep -q '@type \.)' "$SCRATCH/solidity-highlights.scm" && { echo "solidity query patch did not apply" >&2; exit 1; }
  emit tsQuerySolidity "$SCRATCH/solidity-highlights.scm"
} > "$Q"

# SHA256SUMS over every vendored file except itself
(cd "$OUT" && { find . -type f -not -name SHA256SUMS | LC_ALL=C sort | while read -r f; do shasum -a 256 "$f"; done
  shasum -a 256 ../../Sources/lide/Queries.generated.swift; } > SHA256SUMS) # the generated queries are covered too
echo "vendored ok"
