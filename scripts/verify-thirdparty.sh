#!/usr/bin/env bash
# Offline. Fails if a vendored file changed, is missing, or is not listed in SHA256SUMS.
set -euo pipefail
D="$(cd "$(dirname "$0")/.." && pwd)/ThirdParty/tree-sitter"
cd "$D"
shasum -a 256 -c SHA256SUMS --quiet
unlisted="$(find . -type f -not -name SHA256SUMS | LC_ALL=C sort | while read -r f; do grep -qF "  $f" SHA256SUMS || echo "$f"; done)"
if [ -n "$unlisted" ]; then echo "not in SHA256SUMS:" >&2; echo "$unlisted" >&2; exit 1; fi
echo "thirdparty ok"
