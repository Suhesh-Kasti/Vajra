#!/data/data/com.termux/files/usr/bin/bash
# Build Schizo.apk on-device with Termux build tools.
set -euo pipefail
cd "$(dirname "$0")"

need() { command -v "$1" >/dev/null 2>&1 || { echo "[-] missing build tool: $1"; exit 1; }; }
need javac; need keytool; need aapt; need d8; need apksigner; need unzip; need python3

mkdir -p build/classes build/dex build/out

# --- android.jar -----------------------------------------------------------
if [ ! -f build/android.jar ]; then
  if [ ! -f build/platform-36.zip ]; then
    echo "[*] Downloading Android platform 36..."
    curl -fL --retry 2 -o build/platform-36.zip \
      https://dl.google.com/android/repository/platform-36_r01.zip
  fi
  echo "[*] Extracting android.jar..."
  unzip -o -j build/platform-36.zip '*/android.jar' -d build/
fi
[ -f build/android.jar ] || { echo "[-] android.jar missing"; exit 1; }

# --- icon ------------------------------------------------------------------
if [ ! -f res/drawable/ic_launcher.png ]; then
  python3 make_icon.py
fi

# --- compile ---------------------------------------------------------------
echo "[*] Compiling Java..."
rm -rf build/classes/* build/dex/*
javac -source 8 -target 8 -bootclasspath build/android.jar \
  -d build/classes $(find src -name '*.java')

echo "[*] Dexing..."
d8 --lib build/android.jar --min-api 24 --output build/dex \
  $(find build/classes -name '*.class')

# --- package ---------------------------------------------------------------
echo "[*] Packaging resources..."
aapt package -f -M AndroidManifest.xml -S res -A assets \
  -I build/android.jar -0 arsc -F build/out/unaligned.apk

echo "[*] Adding classes.dex..."
python3 - <<'PY'
import zipfile
with zipfile.ZipFile('build/out/unaligned.apk', 'a', zipfile.ZIP_DEFLATED) as z:
    z.write('build/dex/classes.dex', 'classes.dex')
PY

# --- align (optional) ------------------------------------------------------
ALIGNED=build/out/unaligned.apk
if command -v zipalign >/dev/null 2>&1; then
  echo "[*] Aligning..."
  zipalign -f -p 4 build/out/unaligned.apk build/out/aligned.apk
  ALIGNED=build/out/aligned.apk
else
  echo "[!] zipalign not found; signing as-is (targetSdk 29)"
fi

# --- sign ------------------------------------------------------------------
if [ ! -f build/schizo.keystore ]; then
  echo "[*] Creating debug keystore..."
  keytool -genkeypair -v -keystore build/schizo.keystore -alias schizo \
    -keyalg RSA -keysize 2048 -validity 10000 \
    -storepass schizo123 -keypass schizo123 \
    -dname "CN=Schizo, O=Schizo, C=NP" >/dev/null
fi

echo "[*] Signing..."
apksigner sign --ks build/schizo.keystore --ks-key-alias schizo \
  --ks-pass pass:schizo123 --key-pass pass:schizo123 \
  --out build/VAJRA.apk "$ALIGNED"
apksigner verify --print-certs build/VAJRA.apk | head -5

echo "[+] Built: $PWD/build/VAJRA.apk"
echo "    Install: su -c 'pm install -r $PWD/build/VAJRA.apk'"
