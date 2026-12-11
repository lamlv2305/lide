#!/usr/bin/env bash
# Offline. Fails if a vendored file changed or is missing, or if the file list differs from SHA256SUMS in any way.
# SHA256SUMS lists every file under ThirdParty/tree-sitter plus the generated Sources/lide/Queries.generated.swift.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/ThirdParty/tree-sitter"
Q=../../Sources/lide/Queries.generated.swift
bad="$(grep -v -E '^[0-9a-f]{64}  \./?[^[:space:]]+$' SHA256SUMS || true)"
if [ -n "$bad" ]; then echo "malformed lines in SHA256SUMS:" >&2; echo "$bad" >&2; exit 1; fi
shasum -a 256 -c SHA256SUMS --quiet
listed="$(sed -E 's/^[0-9a-f]{64}  //' SHA256SUMS | LC_ALL=C sort)"
actual="$( (find . -type f -not -name SHA256SUMS; echo "$Q") | LC_ALL=C sort)"
if [ "$listed" != "$actual" ]; then
  echo "SHA256SUMS and files differ (< listed, > on disk):" >&2
  diff <(echo "$listed") <(echo "$actual") >&2 || true
  exit 1
fi
echo "thirdparty ok"
