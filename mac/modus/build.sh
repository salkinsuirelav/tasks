#!/bin/bash
# Baut Modus.app aus den Quellen (braucht nur die Xcode Command Line Tools).
set -euo pipefail
cd "$(dirname "$0")"

VERSION="0.2.6"
APP="build/Modus.app"
ARCH="$(uname -m)"

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "→ Kompiliere ($ARCH) …"
swiftc -O -target "${ARCH}-apple-macos14.0" Sources/*.swift \
  -o "$APP/Contents/MacOS/Modus" \
  -framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement

echo "→ Icon …"
ICONSET="build/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.niklas.modus</string>
  <key>CFBundleName</key><string>Modus</string>
  <key>CFBundleDisplayName</key><string>Modus</string>
  <key>CFBundleExecutable</key><string>Modus</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Feste lokale Signatur (Freigaben bleiben bei Updates), sonst ad-hoc.
if [ "${MODUS_ADHOC:-0}" = "1" ]; then
  codesign --force --sign - --identifier com.niklas.modus "$APP"
else
  bash sign.sh "$APP" || [ "${MODUS_REQUIRE_SIGN:-0}" != "1" ] || { echo "✗ Feste Signatur verlangt, aber fehlgeschlagen"; exit 1; }
fi
echo "✓ Fertig: $(pwd)/$APP"
