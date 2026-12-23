#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export JAVA_HOME=${JAVA_HOME:-"$PWD/.build/jdk/Contents/Home"}
tools=${ANDROID_BUILD_TOOLS:-"$PWD/.build/tools/android-15"}
export PATH="$JAVA_HOME/bin:$tools:$PATH"
platform=${ANDROID_JAR:-"$PWD/.build/platform/android-36/android.jar"}
out=.build/lab
mkdir -p "$out"/{classes,java,MyTrans.app/Contents/{MacOS,Resources}}
# Isolate protocol code under the test package; quit the regular apps before running.
for src in Fast Wire BlockCodec Delta; do
    sed -e 's/^package my.trans;/package my.trans.lab;/' "android/src/my/trans/$src.java" > "$out/java/$src.java"
done
aapt2 link -I "$platform" --manifest research/device/AndroidManifest.xml -o "$out/lab.apk"
javac -source 8 -target 8 -bootclasspath "$platform:$tools/core-lambda-stubs.jar" -d "$out/classes" "$out"/java/*.java research/device/Runner.java
d8 --lib "$platform" --min-api 31 --output "$out" "$out"/classes/my/trans/lab/*.class
(cd "$out" && zip -q lab.apk classes.dex)
key="$HOME/Library/Application Support/MyTrans/signing"
apksigner sign --ks "$key/phone.p12" --ks-pass "file:$key/password" "$out/lab.apk"
cp mac/Transport.swift "$out/Transport.swift"
cp mac/Info.plist "$out/MyTrans.app/Contents/"
cp "${ADB_PATH:-$PWD/.build/adb/platform-tools/adb}" "$out/MyTrans.app/Contents/Resources/adb"
swiftc -O -swift-version 5 "$out/Transport.swift" mac/USB.swift research/device/main.swift -o "$out/MyTrans.app/Contents/MacOS/MyTrans"
codesign -f -s - "$out/MyTrans.app"
