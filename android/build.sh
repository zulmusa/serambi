#!/usr/bin/env bash
# Build the Serambi Android shell with the SDK tools directly.
#
# No Gradle, no network: aapt2 -> javac -> d8 -> zipalign -> apksigner, which is
# all a single-activity WebView wrapper needs. Everything machine-specific is
# discovered, not assumed.
#
# Needs: Android SDK (build-tools + one platform), a JDK 17+, and a python with
# Pillow for the launcher icons. Set ANDROID_HOME / JAVA_HOME / SERAMBI_PY to
# override discovery.
set -euo pipefail
cd "$(dirname "$0")"

say() { printf '%s\n' "$*"; }
die() { printf '%s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- SDK
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
[ -d "$SDK" ] || die "Android SDK not found at $SDK
Install Android Studio or the command-line tools, then set ANDROID_HOME."

BT=$(ls -1d "$SDK"/build-tools/*/ 2>/dev/null | sort -V | tail -1)
[ -n "${BT:-}" ] || die "No build-tools under $SDK/build-tools — install them in the SDK Manager."
PLATFORM_JAR=$(ls -1d "$SDK"/platforms/android-*/android.jar 2>/dev/null | sort -V | tail -1)
[ -n "${PLATFORM_JAR:-}" ] || die "No platform android.jar under $SDK/platforms — install one."
say "SDK      : $SDK"
say "build-tools: $BT"
say "platform : $PLATFORM_JAR"

# ---------------------------------------------------------------- JDK
if [ -z "${JAVA_HOME:-}" ]; then
  if [ -x /usr/libexec/java_home ]; then
    JAVA_HOME=$(/usr/libexec/java_home -v 17 2>/dev/null || /usr/libexec/java_home 2>/dev/null || true)
  fi
fi
if [ -z "${JAVA_HOME:-}" ] && [ -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]; then
  JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi
[ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/javac" ] || die \
"No JDK found. Install JDK 17+ or set JAVA_HOME.
Android Studio's bundled JDK works: $HOME/../Applications/Android Studio.app/Contents/jbr/Contents/Home"
# d8/apksigner shell out to `java`, which is often not on PATH.
export JAVA_HOME
export PATH="$JAVA_HOME/bin:$PATH"
JAVAC="$JAVA_HOME/bin/javac"
KEYTOOL="$JAVA_HOME/bin/keytool"
say "JDK      : $JAVA_HOME"

# ---------------------------------------------------------------- python
PY="${SERAMBI_PY:-}"
if [ -z "$PY" ]; then
  for p in "$HOME"/.hermes/installs/*/environments/*/venv/bin/python; do
    [ -x "$p" ] && { PY="$p"; break; }
  done
fi
[ -n "$PY" ] || PY=$(command -v python3 || true)
[ -n "$PY" ] || die "No python found for the icon generator (set SERAMBI_PY)."
env -u PYTHONPATH "$PY" -c "import PIL" 2>/dev/null || die \
"$PY cannot import Pillow, which icons.py needs.
  $PY -m pip install pillow    (or set SERAMBI_PY to a python that has it)"

# ---------------------------------------------------------------- settings
PKG="dev.serambi.app"
MIN_SDK=24
TARGET_SDK=34
DATA="${SERAMBI_HOME:-$HOME/.serambi}"
KS="${SERAMBI_KS:-$DATA/android.keystore}"
PASSFILE="$DATA/android.keystore.pass"
# Keep this alias: it is baked into the existing signing key. Changing it
# produces a different certificate and breaks updates for installed copies.
ALIAS="awangchat"
NAME="Serambi"

mkdir -p "$DATA"

# A per-install signing key. Committing a keystore would let anyone ship an
# "update" to your users, so it is generated once and never checked in.
if [ -z "${SERAMBI_KS_PASS:-}" ]; then
  if [ ! -f "$PASSFILE" ]; then
    (umask 077; head -c 24 /dev/urandom | base64 | tr -d '/+=' >"$PASSFILE")
  fi
  SERAMBI_KS_PASS=$(cat "$PASSFILE")
fi

say "package  : $PKG"
say "keystore : $KS"

# ---------------------------------------------------------------- icons
say "== icons"
env -u PYTHONPATH "$PY" icons.py

# ---------------------------------------------------------------- compile
say "== clean"
rm -rf build out
mkdir -p build/classes build/dex build/gen out res/values

# the label lives in strings.xml; make sure it is ours even after an edit
cat >res/values/strings.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="app_name">$NAME</string>
</resources>
XML

say "== resources (aapt2)"
"$BT/aapt2" compile --dir res -o build/res.zip
"$BT/aapt2" link \
  -o build/base.apk \
  -I "$PLATFORM_JAR" \
  --manifest AndroidManifest.xml \
  --min-sdk-version $MIN_SDK \
  --target-sdk-version $TARGET_SDK \
  build/res.zip

say "== java"
"$JAVAC" -source 17 -target 17 -nowarn \
  -classpath "$PLATFORM_JAR" \
  -d build/classes \
  src/dev/serambi/app/MainActivity.java

say "== dex (d8)"
"$BT/d8" --lib "$PLATFORM_JAR" --min-api $MIN_SDK \
  --output build/dex \
  build/classes/dev/serambi/app/*.class

say "== package"
cp build/base.apk build/app.apk
( cd build/dex && zip -q ../app.apk classes.dex )
"$BT/zipalign" -f -p 4 build/app.apk build/app-aligned.apk

say "== sign"
if [ ! -f "$KS" ]; then
  "$KEYTOOL" -genkeypair -keystore "$KS" -alias "$ALIAS" \
    -keyalg RSA -keysize 2048 -validity 10000 \
    -storepass "$SERAMBI_KS_PASS" -keypass "$SERAMBI_KS_PASS" \
    -dname "CN=$NAME, O=Serambi, C=MY" >/dev/null 2>&1
  say "   created $KS"
fi
"$BT/apksigner" sign --ks "$KS" --ks-key-alias "$ALIAS" \
  --ks-pass "pass:$SERAMBI_KS_PASS" --key-pass "pass:$SERAMBI_KS_PASS" \
  --out "out/Serambi.apk" build/app-aligned.apk
"$BT/apksigner" verify --print-certs "out/Serambi.apk" | head -3

say ""
ls -lh out/Serambi.apk | awk '{print "APK:", $9, $5}'
say "Install: adb install -r out/Serambi.apk"
