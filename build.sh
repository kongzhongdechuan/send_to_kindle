#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [[ ${1:-} == test ]]; then
    ./swift-build.sh Sources/Library.swift Sources/Server.swift Tests/Transfers.swift -o .build/Transfers
    exec .build/Transfers
fi
app=KindleShelf.app
./swift-build.sh -O Sources/*.swift -o .build/KindleShelf
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
cp .build/KindleShelf "$app/Contents/MacOS/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Built $PWD/$app"
