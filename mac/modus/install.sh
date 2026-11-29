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

mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/Modus.app"
cp -R "$SRC/build/Modus.app" "$HOME/Applications/"

# Neue Build-Signatur = alte Bedienungshilfen-Freigabe passt nicht mehr → zurücksetzen,
# dann fragt macOS beim Start sauber neu.
tccutil reset Accessibility com.niklas.modus >/dev/null 2>&1 || true
tccutil reset ScreenCapture com.niklas.modus >/dev/null 2>&1 || true

open "$HOME/Applications/Modus.app"
echo "✓ Modus ist installiert: ~/Applications/Modus.app"
echo "  Jetzt in System Settings → Privacy & Security → Accessibility „Modus“ einschalten."
echo "  Für die Vorschau zusätzlich: Privacy & Security → Screen & System Audio Recording → Modus."
