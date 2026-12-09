#!/usr/bin/env bash
# One command to compile Pckt into an installable APK on your own computer.
#
#   ./build_apk.sh            # arm64 APK (all modern phones)  -> dist/pckt-vX.Y.Z-arm64.apk
#   ./build_apk.sh universal  # one APK that also runs on 32-bit / x86 devices
#
# Needs: Flutter 3.47.x (https://docs.flutter.dev/install), JDK 17+ and the Android SDK
# (Android Studio installs both). Run `flutter doctor` first if anything below fails.
# No computer? Push this folder to GitHub: .github/workflows/build-pckt-apk.yml builds it for you.
set -euo pipefail
cd "$(dirname "$0")"

MODE="${1:-arm64}"
command -v flutter >/dev/null || { echo "Flutter is not installed or not on PATH."; exit 1; }
command -v keytool >/dev/null || { echo "keytool (JDK) not found. Install a JDK (17 or newer)."; exit 1; }

# --- one signing key, reused for every build, so updates install over the old app ---
KEY_DIR="${PCKT_KEY_DIR:-$HOME/.pckt-signing}"
KS="$KEY_DIR/pckt.jks"
PASS="pckt-sideload-key"
mkdir -p "$KEY_DIR"
if [ ! -f "$KS" ]; then
  echo ">> Creating your signing key in $KS (back this file up; it is needed for every update)"
  keytool -genkeypair -keystore "$KS" -storetype PKCS12 -alias pckt -keyalg RSA -keysize 2048 \
    -validity 36500 -storepass "$PASS" -keypass "$PASS" -dname "CN=Pckt Sideload, OU=Dev, O=Pckt, C=IN"
fi
cat > android/key.properties <<EOP
storePassword=$PASS
keyPassword=$PASS
keyAlias=pckt
storeFile=$KS
EOP

echo ">> Fetching packages"
flutter pub get
echo ">> Generating database code"
dart run build_runner build --delete-conflicting-outputs

echo ">> Building release APK ($MODE)"
if [ "$MODE" = "universal" ]; then
  flutter build apk --release --no-tree-shake-icons
  SUFFIX="universal"
else
  flutter build apk --release --target-platform android-arm64 --no-tree-shake-icons
  SUFFIX="arm64"
fi

VER=$(grep -E '^version:' pubspec.yaml | head -1 | sed -E 's/version:\s*//; s/\+.*//' | tr -d ' \r')
mkdir -p dist
cp build/app/outputs/flutter-apk/app-release.apk "dist/pckt-v$VER-$SUFFIX.apk"
echo
echo "Done: dist/pckt-v$VER-$SUFFIX.apk"
echo "Copy it to your phone and open it (allow 'install unknown apps' once)."
