#!/bin/zsh
set -euo pipefail
BT=/opt/homebrew/share/android-commandlinetools/build-tools/34.0.0
SDK=/opt/homebrew/share/android-commandlinetools
PLATFORM=$SDK/platforms/android-34/android.jar
cd "$(dirname "$0")/android"
rm -rf build && mkdir -p build/gen build/classes build/dex
$BT/aapt2 compile --dir app/src/main/res -o build/res.zip
$BT/aapt2 link -o build/base.apk -I $PLATFORM --manifest app/src/main/AndroidManifest.xml --java build/gen build/res.zip
javac -source 8 -target 8 -cp "$PLATFORM:build/gen" -d build/classes app/src/main/java/com/beamdrop/*.java build/gen/com/beamdrop/R.java
(cd build/classes && jar cf ../classes.jar .)
d8 --release --output build/dex --lib $PLATFORM build/classes.jar
cp build/base.apk build/app.apk
(cd build/dex && zip -q ../app.apk classes.dex)
$BT/zipalign -p 4 build/app.apk build/app-aligned.apk
KS=build/debug.keystore
[ -f "$KS" ] || keytool -genkeypair -keystore "$KS" -storepass android -alias androiddebugkey -keypass android -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Android Debug,O=Android,C=US" >/dev/null 2>&1
$BT/apksigner sign --ks "$KS" --ks-pass pass:android --key-pass pass:android --ks-key-alias androiddebugkey build/app-aligned.apk
cp build/app-aligned.apk ~/Desktop/Beam.apk
echo "Built and copied to ~/Desktop/Beam.apk"
