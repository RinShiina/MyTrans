#!/bin/bash
# Offline tests. No paired device, live Wi-Fi change or adb required.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./tests/codec/test.sh
./tests/session/test.sh
python3 -B tests/delta/test.py
swiftc mac/PartialStore.swift mac/Delta.swift tests/resume/main.swift -o "$work/resume"
"$work/resume"
swiftc mac/Direct.swift tests/direct/main.swift -o "$work/direct"
"$work/direct"
swiftc mac/Transport.swift mac/USB.swift tests/offer/main.swift -o "$work/offer"
"$work/offer"
