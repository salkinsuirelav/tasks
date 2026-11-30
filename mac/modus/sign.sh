#!/bin/bash
# Signiert Modus.app mit einem festen, selbst erstellten Zertifikat.
# Gleiche Signatur bei jedem Build → macOS behält die Freigaben (Accessibility,
# Screen Recording) über Updates hinweg.
# Das Zertifikat liegt nur auf diesem Mac, in einem eigenen Schlüsselbund unter
# ~/Library/Application Support/Modus/signing (der Login-Schlüsselbund bleibt unberührt).
# Klappt etwas nicht, wird ad-hoc signiert wie bisher (Exit-Code 2).
# Aufruf: bash sign.sh <Pfad zur .app>
set -uo pipefail
APP="$1"
CN="Modus Local Signing"
DIR="$HOME/Library/Application Support/Modus/signing"
KC="$DIR/modus-signing.keychain-db"
PWF="$DIR/password"

adhoc() {
  echo "  ! Feste Signatur nicht möglich ($1) → ad-hoc."
  codesign --force --sign - --identifier com.niklas.modus "$APP"
  exit 2
}

setup() {
  echo "→ Erstelle einmalig ein lokales Signier-Zertifikat …"
  rm -rf "$DIR"
  mkdir -p "$DIR" && chmod 700 "$DIR"
  openssl rand -hex 24 > "$PWF" && chmod 600 "$PWF"
  local pw; pw="$(cat "$PWF")"
  local t; t="$(mktemp -d)"
  cat > "$t/req.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $CN
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
  openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$t/req.cnf" \
    -keyout "$t/key.pem" -out "$t/cert.pem" >/dev/null 2>&1 || { rm -rf "$t"; return 1; }
  openssl pkcs12 -export -inkey "$t/key.pem" -in "$t/cert.pem" -name "$CN" -out "$t/id.p12" \
    -passout "pass:$pw" -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 >/dev/null 2>&1 \
  || openssl pkcs12 -export -legacy -inkey "$t/key.pem" -in "$t/cert.pem" -name "$CN" -out "$t/id.p12" \
    -passout "pass:$pw" >/dev/null 2>&1 || { rm -rf "$t"; return 1; }
  security create-keychain -p "$pw" "$KC" >/dev/null 2>&1 || { rm -rf "$t"; return 1; }
  security set-keychain-settings "$KC"
  security unlock-keychain -p "$pw" "$KC"
  security import "$t/id.p12" -k "$KC" -P "$pw" -T /usr/bin/codesign >/dev/null 2>&1 || { rm -rf "$t"; return 1; }
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pw" "$KC" >/dev/null 2>&1 || true
  cp "$t/cert.pem" "$DIR/cert.pem"
  rm -rf "$t"
}

command -v openssl >/dev/null || adhoc "openssl fehlt"
[ -f "$KC" ] && [ -f "$PWF" ] || setup || adhoc "Zertifikat konnte nicht erstellt werden"

PW="$(cat "$PWF")"
security unlock-keychain -p "$PW" "$KC" 2>/dev/null || adhoc "Schlüsselbund gesperrt"
HASH="$(security find-certificate -c "$CN" -Z "$KC" 2>/dev/null | awk '/SHA-1/{print $NF; exit}')"
[ -n "$HASH" ] || adhoc "Zertifikat nicht gefunden"

try_sign() {
  codesign --force --keychain "$KC" --sign "$HASH" --identifier com.niklas.modus "$APP" 2>"$DIR/last-error.txt"
}

echo "→ Signiere (fest: $CN) …"
if ! try_sign; then
  # codesign findet die Identität oft nur, wenn der Schlüsselbund in der Suchliste steht.
  if ! security list-keychains -d user | grep -q "modus-signing"; then
    CUR=()
    while IFS= read -r k; do k="${k//\"/}"; k="${k#"${k%%[![:space:]]*}"}"; [ -n "$k" ] && CUR+=("$k"); done \
      < <(security list-keychains -d user)
    security list-keychains -d user -s "${CUR[@]}" "$KC"
  fi
  if ! try_sign; then
    # Letzter Versuch: Zertifikat für Code-Signing vertrauen (macOS fragt evtl. einmal nach dem Passwort).
    security add-trusted-cert -r trustRoot -p codeSign -k "$KC" "$DIR/cert.pem" 2>/dev/null || true
    if ! try_sign; then
      security find-identity -p codesigning "$KC" || true
      adhoc "codesign: $(head -1 "$DIR/last-error.txt")"
    fi
  fi
fi
codesign --verify "$APP" 2>/dev/null || adhoc "Prüfung fehlgeschlagen"
exit 0
