#!/usr/bin/env bash
# Build + sign VAJRA APK on a standard Android SDK (GitHub Actions Ubuntu).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

VERSION="${VERSION:?VERSION is required}"
VERSION_CODE="${VERSION_CODE:-1}"
TAG="${TAG:-v$VERSION}"

SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
[ -n "$SDK" ] || { echo "[-] ANDROID_HOME / ANDROID_SDK_ROOT is not set"; exit 1; }

if [ -f "$SDK/platforms/android-36/android.jar" ]; then
  ANDROID_JAR="$SDK/platforms/android-36/android.jar"
else
  ANDROID_JAR="$(find "$SDK/platforms" -name android.jar 2>/dev/null | sort -V | tail -n1)"
fi
[ -n "${ANDROID_JAR:-}" ] && [ -f "$ANDROID_JAR" ] || { echo "[-] android.jar not found"; exit 1; }

BUILD_TOOLS="$(find "$SDK/build-tools" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -V | tail -n1)"
[ -n "${BUILD_TOOLS:-}" ] || { echo "[-] Android build-tools not found"; exit 1; }

echo "[*] SDK: $SDK"
echo "[*] android.jar: $ANDROID_JAR"
echo "[*] build-tools: $BUILD_TOOLS"
echo "[*] version: $VERSION ($VERSION_CODE) tag=$TAG"

rm -rf build/ci
mkdir -p build/ci/classes build/ci/dex build/ci/out

# Patch versionName/versionCode only in the build copy.
sed -E \
  -e "s/android:versionCode=\"[0-9]+\"/android:versionCode=\"${VERSION_CODE}\"/" \
  -e "s/android:versionName=\"[^\"]*\"/android:versionName=\"${VERSION}\"/" \
  AndroidManifest.xml > build/ci/AndroidManifest.xml

echo "[*] Compiling Java..."
javac -source 8 -target 8 -bootclasspath "$ANDROID_JAR" \
  -d build/ci/classes $(find src -name '*.java')

echo "[*] Dexing..."
"$BUILD_TOOLS/d8" --lib "$ANDROID_JAR" --min-api 24 --output build/ci/dex \
  $(find build/ci/classes -name '*.class')

echo "[*] Packaging..."
"$BUILD_TOOLS/aapt" package -f \
  -M build/ci/AndroidManifest.xml -S res -A assets \
  -I "$ANDROID_JAR" -0 arsc -F build/ci/out/unaligned.apk

python3 - <<'PY'
import zipfile
with zipfile.ZipFile('build/ci/out/unaligned.apk', 'a', zipfile.ZIP_DEFLATED) as z:
    z.write('build/ci/dex/classes.dex', 'classes.dex')
PY

"$BUILD_TOOLS/zipalign" -f -p 4 build/ci/out/unaligned.apk build/ci/out/aligned.apk

# Signing: prefer repository keystore, or decode the optional base64 secret.
KEYSTORE="${SIGNING_KEYSTORE:-signing/schizo.keystore}"
KS_PASS="${KEYSTORE_PASSWORD:-schizo123}"
KEY_ALIAS="${KEY_ALIAS:-schizo}"
KEY_PASS="${KEY_PASSWORD:-schizo123}"

if [ -n "${SIGNING_KEYSTORE_BASE64:-}" ]; then
  echo "[*] Using signing key from secret"
  printf '%s' "$SIGNING_KEYSTORE_BASE64" | base64 -d > build/ci/keystore.jks
  KEYSTORE="build/ci/keystore.jks"
fi
[ -f "$KEYSTORE" ] || { echo "[-] keystore not found: $KEYSTORE"; exit 1; }

OUT_APK="build/VAJRA-${TAG}.apk"
echo "[*] Signing..."
"$BUILD_TOOLS/apksigner" sign \
  --ks "$KEYSTORE" --ks-key-alias "$KEY_ALIAS" \
  --ks-pass "pass:${KS_PASS}" --key-pass "pass:${KEY_PASS}" \
  --out "$OUT_APK" build/ci/out/aligned.apk

cp "$OUT_APK" build/VAJRA.apk
"$BUILD_TOOLS/apksigner" verify --print-certs "$OUT_APK"

echo "[+] Built $OUT_APK ($(stat -c%s "$OUT_APK") bytes)"
