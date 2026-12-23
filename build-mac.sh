#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=dist/MyTrans.app
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources" .build/MyTrans.iconset
cat mac/Icon.swift scripts/icon.swift > .build/icon.swift
swift .build/icon.swift
iconutil -c icns .build/MyTrans.iconset -o "$resources/MyTrans.icns"
adb="${ADB_PATH:-$PWD/.build/adb/platform-tools/adb}"
if [[ -x "$adb" ]]; then
    cp "$adb" "$resources/adb"
    if [[ -f "$(dirname "$adb")/NOTICE.txt" ]]; then
        cp "$(dirname "$adb")/NOTICE.txt" "$resources/NOTICE.txt"
    fi
else
    rm -f "$resources/adb" "$resources/NOTICE.txt"
    echo "Building without USB (set ADB_PATH to include platform-tools)."
fi
cp mac/Info.plist "$app/Contents/"
swiftc -swift-version 5 -O -target arm64-apple-macosx14.0 mac/*.swift -o "$app/Contents/MacOS/MyTrans"
codesign --force --sign - --identifier local.mytrans.desktop "$app"
codesign --verify --strict "$app"
