#!/bin/bash
# Lädt Modus von GitHub, baut es und installiert es nach ~/Applications.
# Aufruf: curl -fsSL https://raw.githubusercontent.com/salkinsuirelav/tasks/main/mac/modus/install.sh | bash
set -euo pipefail
BRANCH="${MODUS_BRANCH:-main}"

if ! xcode-select -p >/dev/null 2>&1; then
  echo "Die Xcode Command Line Tools fehlen. Es öffnet sich gleich ein Installationsfenster."
  echo "Danach diesen Befehl einfach nochmal ausführen."
  xcode-select --install || true
  exit 1
fi

TMP="$(mktemp -d)"
echo "→ Lade Quellcode ($BRANCH) …"
curl -fsSL "https://codeload.github.com/salkinsuirelav/tasks/tar.gz/refs/heads/$BRANCH" | tar xz -C "$TMP"
SRC="$(ls -d "$TMP"/tasks-*/mac/modus | head -1)"

bash "$SRC/build.sh"

echo "→ Beende alte Version (falls offen) …"
osascript -e 'tell application id "com.niklas.modus" to quit' >/dev/null 2>&1 || true
sleep 1

# Alte Signatur merken: bleibt sie gleich, behalten wir die Freigaben.
OLD_REQ="$(codesign -d -r- "$HOME/Applications/Modus.app" 2>/dev/null | grep designated || true)"
NEW_REQ="$(codesign -d -r- "$SRC/build/Modus.app" 2>/dev/null | grep designated || true)"

mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/Modus.app"
cp -R "$SRC/build/Modus.app" "$HOME/Applications/"

if [ -n "$NEW_REQ" ] && [ "$OLD_REQ" = "$NEW_REQ" ] && ! grep -q cdhash <<<"$NEW_REQ"; then
  KEEP=1
else
  # Neue Signatur = alte Freigaben passen nicht mehr → zurücksetzen, macOS fragt neu.
  KEEP=0
  tccutil reset Accessibility com.niklas.modus >/dev/null 2>&1 || true
  tccutil reset ScreenCapture com.niklas.modus >/dev/null 2>&1 || true
fi

open "$HOME/Applications/Modus.app"
echo "✓ Modus ist installiert: ~/Applications/Modus.app"
if [ "$KEEP" = "1" ]; then
  echo "  Gleiche Signatur wie vorher → Freigaben bleiben, nichts zu tun."
else
  echo "  Jetzt in System Settings → Privacy & Security → Accessibility „Modus“ einschalten."
  echo "  Für die Vorschau zusätzlich: Privacy & Security → Screen & System Audio Recording → Modus."
  grep -q cdhash <<<"$NEW_REQ" || echo "  (Feste Signatur aktiv: ab dem nächsten Update bleiben die Freigaben erhalten.)"
fi
