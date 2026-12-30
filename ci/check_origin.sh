#!/bin/bash
# Only inspect new release artifacts. Never edit a download's security labels.
set -euo pipefail
item="${1:?Missing release item}"
[[ -e "$item" && ! -L "$item" ]] || exit 1
attributes=$(xattr -r -s "$item")
if [[ "$attributes" == *com.apple.quarantine* ]]; then
    echo "::error::Release input contains download quarantine metadata. Rebuild from clean inputs." >&2
    exit 1
fi
