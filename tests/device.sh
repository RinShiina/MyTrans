#!/bin/bash
# Quit the regular menu bar app before using the separate test client.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PEER:?Set PEER to the exact name of the paired phone}"
dir=.build/test-client/MyTrans.app/Contents
mkdir -p "$dir/MacOS" "$dir/Resources"
cp mac/Info.plist "$dir/"
adb="${ADB_PATH:-$PWD/.build/adb/platform-tools/adb}"
if [[ -x "$adb" ]]; then cp "$adb" "$dir/Resources/adb"; fi
swiftc -O -swift-version 5 mac/{Transport,Transfer,USB,BlockCodec,Delta,PartialStore}.swift tests/main.swift -o "$dir/MacOS/MyTrans"
codesign -f -s - "$dir/.."
if [[ "${1:-}" == "--bench" ]]; then
    export BENCH="$PWD/.build/bench"
    mkdir -p "$BENCH"
    dd if=/dev/urandom of="$BENCH/mytrans-bench-0.bin" bs=1048576 count=32
    for i in {1..11}; do ln -f "$BENCH/mytrans-bench-0.bin" "$BENCH/mytrans-bench-$i.bin"; done
fi
exec "$dir/MacOS/MyTrans" "$@" "$PEER"
