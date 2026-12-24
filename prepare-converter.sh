#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Fetch only at build time, and verify the pinned upstream release before extraction.
if [[ "$(uname -m)" != arm64 ]]; then
    echo "This build requires an Apple silicon Mac." >&2
    exit 1
fi
version=0.5.5
archive=".build/epub3-kindle-$version.tar.gz"
digest=44634d191cf726955ed6d99297d47545e04a0f513655e2b762b0eeac8a4a0ea0
mkdir -p .build/converter
if [[ ! -f "$archive" ]]; then
    curl -q -fLsS --retry 2 --max-time 120 \
        "https://github.com/cbz-tools/Epub3-Kindle/releases/download/v$version/epub3-kindle-v$version-macos-arm64.tar.gz" \
        -o "$archive.part"
    mv "$archive.part" "$archive"
fi
echo "$digest  $archive" | shasum -a 256 -c -
tar -xzf "$archive" -C .build/converter epub3-kindle LICENSE THIRDPARTY_LICENSES.md
codesign --verify --strict .build/converter/epub3-kindle
