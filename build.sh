#!/bin/bash
set -eu
cd "$(dirname "$0")"
./prepare-converter.sh
if [[ ${1:-} == test ]]; then
    ./swift-build.sh Sources/Library.swift Sources/Server.swift Sources/EPUB.swift Sources/EPUBRepair.swift Tests/Transfers.swift -o .build/Transfers
    exec .build/Transfers
fi
app=KindleShelf.app
./swift-build.sh -Osize Sources/*.swift -o .build/KindleShelf
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Epub3-Kindle"
cp Info.plist "$app/Contents/"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp .build/KindleShelf .build/converter/epub3-kindle "$app/Contents/MacOS/"
cp .build/converter/{LICENSE,THIRDPARTY_LICENSES.md} "$app/Contents/Resources/Epub3-Kindle/"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
# In-place builds change Contents without updating the bundle's timestamp.
touch "$app"
echo "Built $PWD/$app"
