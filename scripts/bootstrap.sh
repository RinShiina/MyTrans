#!/bin/bash
# Optional local build dependencies, Apple Silicon. Does not install system packages.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
cd .build
download() {
    local url=$1 file=$2 digest=$3
    if [[ ! -e "$file" ]]; then
        curl -fLSs --retry 3 "$url" -o "$file.tmp"
        mv "$file.tmp" "$file"
    fi
    echo "$digest  $file" | shasum -a 256 -c -
}
base=https://dl.google.com/android/repository
download "$base/platform-36_r02.zip" platform.zip 37607369a28c5b640b3a7998868d45898ebcb777565a0e85f9acf36f29631d2e
download "$base/build-tools_r35_macosx.zip" tools.zip 530cdbd1ec315e1477624d7ed2f0f2962108d69f36eddba5894cef9ea2cedb48
download "$base/platform-tools_r37.0.4-darwin.zip" adb.zip afc79bd65189cd57bbd55ee86cecbf5ceac7df986eb44c089fe20b2797112045
download https://cdn.azul.com/zulu/bin/zulu17.70.201-ca-jdk17.0.21.1-macosx_aarch64.tar.gz jdk.tar.gz 098dbf65069d8e0886aaa7f1fd90adc8d8e41e4b80a1bca8d88e308f3c91f97c
for name in platform tools adb; do
    unzip -oq "$name.zip" -d "$name"
done
mkdir -p jdk
tar -xf jdk.tar.gz -C jdk --strip-components 1
