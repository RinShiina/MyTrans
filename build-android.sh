#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export JAVA_HOME=${JAVA_HOME:-"$PWD/.build/jdk/Contents/Home"}
tools=${ANDROID_BUILD_TOOLS:-"$PWD/.build/tools/android-15"}
export PATH="$JAVA_HOME/bin:$tools:$PATH"
platform=${ANDROID_JAR:-"$PWD/.build/platform/android-36/android.jar"}
out=.build/apk
rm -rf "$out"
mkdir -p "$out"/{classes,java} dist
aapt2 compile --dir android/res -o "$out/res.zip"
aapt2 link -I "$platform" --manifest android/AndroidManifest.xml --java "$out/java" -o "$out/base.apk" "$out/res.zip"
javac -encoding UTF-8 -source 8 -target 8 -bootclasspath "$platform:$tools/core-lambda-stubs.jar" -d "$out/classes" "$out/java/my/trans/R.java" android/src/my/trans/*.java
d8 --lib "$platform" --min-api 31 --output "$out" "$out"/classes/my/trans/*.class
(cd "$out" && zip -q base.apk classes.dex)
zipalign -f 4 "$out/base.apk" "$out/aligned.apk"
key="$HOME/Library/Application Support/MyTrans/signing"
mkdir -p "$key"
chmod 700 "$key"
if [ ! -e "$key/phone.p12" ]; then
    umask 077
    openssl rand -hex 32 > "$key/password"
    keytool -genkeypair -keystore "$key/phone.p12" -storepass:file "$key/password" -alias phone -keyalg RSA -keysize 3072 -validity 10000 -dname "CN=MyTrans"
    umask 022
fi
apksigner sign --ks "$key/phone.p12" --ks-pass "file:$key/password" --out dist/MyTrans.apk "$out/aligned.apk"
apksigner verify dist/MyTrans.apk
