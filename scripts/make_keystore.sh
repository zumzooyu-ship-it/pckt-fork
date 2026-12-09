#!/usr/bin/env bash
# Creates ONE signing key for Pckt, so every APK you build can update the previous one.
# Keep pckt-release.jks safe: lose it and you can no longer update the installed app
# (you would have to uninstall it first, which deletes its data - export a backup first).
set -euo pipefail
OUT="${1:-pckt-release.jks}"
read -r -s -p "Choose a keystore password (min 6 chars): " PASS; echo
keytool -genkeypair -keystore "$OUT" -storetype PKCS12 -alias pckt \
  -keyalg RSA -keysize 2048 -validity 36500 \
  -storepass "$PASS" -keypass "$PASS" \
  -dname "CN=Pckt, OU=Personal, O=Pckt, C=IN"
echo
echo "Created $OUT."
echo "For GitHub Actions add these repository secrets (Settings -> Secrets and variables -> Actions):"
echo "  ANDROID_KEYSTORE_PASSWORD = the password you just typed"
echo "  ANDROID_KEY_ALIAS         = pckt"
echo "  ANDROID_KEYSTORE_BASE64   = (the value printed below)"
base64 -w0 "$OUT" 2>/dev/null || base64 "$OUT" | tr -d '\n'
echo
