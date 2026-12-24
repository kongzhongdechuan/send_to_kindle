#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p .build
flags=(-I Sources/CArchive -explicit-module-build -target "$(uname -m)-apple-macosx14.0" -module-cache-path .build/ModuleCache)
# Some Command Line Tools upgrades leave a duplicate SwiftBridging module.
# Hide the legacy declaration only during this compilation.
inc="$(dirname "$(xcrun --find swiftc)")/../include/swift"
if grep -qs 'module SwiftBridging' "$inc/module.modulemap" && grep -qs 'module SwiftBridging' "$inc/bridging.modulemap"; then
    inc="$(cd "$inc" && pwd -P)"
    touch .build/empty.modulemap
    printf '{"version":0,"roots":[{"type":"file","name":"%s/module.modulemap","external-contents":"%s/.build/empty.modulemap"}]}' "$inc" "$PWD" > .build/overlay.json
    flags+=(-vfsoverlay "$PWD/.build/overlay.json")
fi
swiftc "${flags[@]}" "$@"
