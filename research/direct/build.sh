#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=.build/direct
mkdir -p "$out"
if [[ ${1:-} != --mac-only ]]; then
    export JAVA_HOME=${JAVA_HOME:-"$PWD/.build/jdk/Contents/Home"}
    tools=${ANDROID_BUILD_TOOLS:-"$PWD/.build/tools/android-15"}
    export PATH="$JAVA_HOME/bin:$tools:$PATH"
    platform=${ANDROID_JAR:-"$PWD/.build/platform/android-36/android.jar"}
    rm -rf "$out/classes"
    mkdir -p "$out"/{classes,java}
    for src in Fast Wire BlockCodec Delta; do
        sed 's/^package my.trans;/package my.trans.direct;/' "android/src/my/trans/$src.java" > "$out/java/$src.java"
    done
    aapt2 link -I "$platform" --manifest research/direct/AndroidManifest.xml -o "$out/direct.apk"
    javac -source 8 -target 8 -bootclasspath "$platform:$tools/core-lambda-stubs.jar" -d "$out/classes" "$out"/java/*.java research/direct/{Runner,Reverse,PeerExperiment,SharingScan,ScanPermission}.java
    d8 --lib "$platform" --min-api 33 --output "$out" "$out"/classes/my/trans/direct/*.class
    (cd "$out" && zip -q direct.apk classes.dex)
    key="$HOME/Library/Application Support/MyTrans/signing"
    apksigner sign --ks "$key/phone.p12" --ks-pass "file:$key/password" "$out/direct.apk"
fi
swiftc -swift-version 5 -O mac/Transport.swift mac/USB.swift research/direct/{main,Reverse,Offers,Incoming,DirectState,LinkEvents}.swift -o "$out/probe"
