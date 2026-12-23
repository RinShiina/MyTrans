#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export PATH="${JAVA_HOME:-"$PWD/.build/jdk/Contents/Home"}/bin:$PATH"
javac -encoding UTF-8 -d "$work" \
  android/src/my/trans/{Session,Wire,Delta,BlockCodec}.java tests/session/*.java
java -ea -cp "$work" my.trans.Check
