#!/usr/bin/env bash
# Build "Serambi.app" — a real macOS app around the panel — and install it.
#
#   ./build.sh              build and copy to /Applications
#   ./build.sh --no-install build only (leaves ./build/Serambi.app)
#
# Requires the Xcode command line tools (swiftc, codesign, iconutil, sips).
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Serambi"
BUNDLE_ID="dev.serambi.app"
VERSION="0.1.0"
TITLE="Serambi"

BUILD="build"
APP="$BUILD/$APP_NAME.app"
INSTALL="/Applications/$APP_NAME.app"

INSTALL_IT=1
for a in "$@"; do
  case "$a" in
    --no-install) INSTALL_IT=0 ;;
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  esac
done

die() { printf '%s\n' "$*" >&2; exit 1; }
command -v swiftc >/dev/null 2>&1 || die \
"swiftc not found. Install the Xcode command line tools:
  xcode-select --install"

echo "==> cleaning"
rm -rf "$BUILD" "$APP"
mkdir -p "$BUILD"

echo "==> icon"
swiftc -O -o "$BUILD/make_icon" make_icon.swift
"$BUILD/make_icon" "$BUILD/icon.png"

ICONSET="$BUILD/AppIcon.iconset"
mkdir -p "$ICONSET"
for spec in "16 16x16" "32 16x16@2x" "32 32x32" "64 32x32@2x" \
            "128 128x128" "256 128x128@2x" "256 256x256" "512 256x256@2x" \
            "512 512x512" "1024 512x512@2x"; do
  size="${spec%% *}"; name="${spec##* }"
  sips -z "$size" "$size" "$BUILD/icon.png" --out "$ICONSET/icon_$name.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$BUILD/AppIcon.icns"
echo "    $(du -h "$BUILD/AppIcon.icns" | cut -f1) icns"

echo "==> compiling app"
# shellcheck disable=SC2086
swiftc -O -o "$BUILD/Serambi" main.swift -framework Cocoa -framework WebKit

echo "==> assembling bundle"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD/Serambi" "$APP/Contents/MacOS/Serambi"
cp "$BUILD/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$TITLE</string>
  <key>CFBundleExecutable</key><string>Serambi</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key>
  <string>MIT. Copyright (c) 2026 zul.musa. A sidecar for Hermes Agent; not affiliated with Nous Research.</string>
  <!-- The panel is served over plain HTTP: loopback normally, a tailnet name if
       you point the app elsewhere. ATS would block both without this. -->
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key><true/>
    <key>NSAllowsLocalNetworking</key><true/>
  </dict>
</dict>
</plist>
PLIST

echo "==> ad-hoc signing"
codesign --force --deep --sign - "$APP" 2>/dev/null || echo "    (signing skipped)"
codesign --verify --deep --strict "$APP" 2>/dev/null && echo "    signature verified"

if [ "$INSTALL_IT" = "1" ]; then
  echo "==> installing to /Applications"
  rm -rf "$INSTALL"
  cp -R "$APP" "$INSTALL"
  # Register with Launch Services so Spotlight and Dock find it immediately.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -f "$INSTALL" 2>/dev/null || true
  echo
  echo "installed: $INSTALL"
else
  echo
  echo "built: $APP"
fi
du -sh "${INSTALL_IT:+$INSTALL}" 2>/dev/null | awk '{print "size: "$1}' || true
echo
echo "First run: Serambi ▸ Set Server Address… (⌘,) to point it at your panel."
