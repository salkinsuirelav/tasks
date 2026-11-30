# Modus – Dock-Modi & App-Switcher für den Mac

Kleine Menüleisten-App (Swift, kein Xcode-Projekt nötig).

## Was sie kann (v0.1)

**Dock-Modi**
- Beliebig viele Modi, Start mit **Normal** und **Trading**.
- Wechsel tauscht die Apps im Dock (rechter Teil mit Ordnern/Papierkorb bleibt).
- Pro Modus optional: Apps starten, andere Apps ausblenden, Dock automatisch ausblenden, einen Apple-Kurzbefehl ausführen (z. B. Fokus „Trading“ an).
- Wechseln: Menüleiste, `⌃⌥1` … `⌃⌥9`, `⌃⌥0` = zwischen den letzten zwei Modi.
- Beim ersten Start wird dein jetziges Dock gesichert („Original-Dock wiederherstellen“).

**App-/Fenster-Switcher** (ersetzt `⌘Tab` bzw. AltTab)
- Liste links, **große Live-Vorschau** des gewählten Fensters rechts (braucht „Screen & System Audio Recording“; ohne läuft alles außer der Vorschau).
- Fenster auf anderen Bildschirmen (z. B. iPad über Sidecar) sind markiert.
- Zeigt **Fenster** (mit Titel), nicht nur Apps; zuletzt benutzte zuerst.
- **Tippen zum Suchen**, während `⌘` gehalten wird (`tv` → TradingView).
- `1`–`9` und `0` (=10) springen sofort zum Fenster, Pfeile/Tab/Shift+Tab wählen, `Esc` bricht ab.
- **Modus-bewusst**: Apps des aktiven Modus zuerst (oder nur diese).

## Installieren

Im Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/salkinsuirelav/tasks/main/mac/modus/install.sh | bash
```

Das Skript lädt den Code, baut die App und legt sie nach `~/Applications/Modus.app`.
Falls die Xcode Command Line Tools fehlen, öffnet sich ein Installer; danach den Befehl nochmal ausführen.

Lokal bauen: `bash mac/modus/build.sh` → `mac/modus/build/Modus.app`.

## Rechte

- **Bedienungshilfen** (Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen → Modus an).
  Nötig für den Switcher (Tastatur abfangen, Fenster nach vorne holen). Ohne Freigabe laufen nur die Dock-Modi.
- Ab 0.2.5 signiert der Build mit einem festen lokalen Zertifikat (eigener Schlüsselbund unter `~/Library/Application Support/Modus/signing`). Freigaben bleiben bei Updates erhalten; nur beim ersten Wechsel einmal neu einschalten.

## Wenn etwas hakt

- `⌘Tab` geht gar nicht mehr: Menüleiste → Modus → Einstellungen → Allgemein → „Apples ⌘Tab wieder einschalten“, oder Modus beenden.
- Dock kaputt: Menü → „Original-Dock wiederherstellen“.
- Einstellungen: `~/Library/Application Support/Modus/config.json`.

## Aufbau

| Datei | Inhalt |
|---|---|
| `Sources/Models.swift` | Modus, Switcher-Einstellungen, Config |
| `Sources/Store.swift` | JSON speichern/laden, Erststart |
| `Sources/Dock.swift` | Dock lesen/schreiben (`com.apple.dock`), Dock neu starten |
| `Sources/ModeController.swift` | Modus-Wechsel, globale Kurzbefehle, Einblendung |
| `Sources/Switcher.swift` | Fenster einsammeln, Event-Tap, Switcher-Fenster |
| `Sources/SettingsView.swift` | Einstellungsfenster (SwiftUI) |
| `Sources/main.swift` | Menüleiste, App-Start |
| `sign.sh` | Feste lokale Signatur (Freigaben überleben Updates) |
