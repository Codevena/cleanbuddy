# Cleanbuddy — Design Spec

**Datum:** 2026-06-22
**Status:** Approved (Brainstorming abgeschlossen)
**Autor:** Markus (codevena)

## 1. Zweck & Problem

Markus' Mac (460-GB-Datenpartition) läuft regelmäßig voll. Stand 2026-06-22:
**13 GB frei (97 % belegt)**. Die größten Brocken (echte Belegung per `du`, nicht
scheinbare `ls`-Größe):

| Quelle | Echte Größe | Risiko beim Löschen |
|---|---|---|
| `Docker.raw` (sparse, scheinbar 460 GB) | **62 GB** | guarded — nie Volumes |
| `~/Library/pnpm/store` | 16 GB | risikolos (prune) |
| `~/Developer` (`.next` + `node_modules`) | 38 GB | risikolos (regeneriert) |
| System-Caches (playwright, trivy, Xcode DerivedData) | ~mehrere GB | risikolos |

Es existiert bereits `~/Developer/cleanup.sh` mit solider Scan-/Balken-/Top-N-Logik
für `.next` + `node_modules`. Cleanbuddy **ersetzt** dieses Skript und übernimmt
dessen Reporting-Logik.

**Cleanbuddy** ist ein schickes, modulares Bash-Tool mit gum-TUI (manuell) plus
einem launchd-Wächter (automatischer „Frühjahrsputz"). Es löscht **ausschließlich
Wegwerf-Daten** (Build-Caches, Pakete, inaktive node_modules) — **niemals**
Quellcode, Git, `.env` oder Docker-Volumes. Worst Case = langsamerer nächster Build
oder ein `pnpm install`.

## 2. Entscheidungen (aus dem Brainstorming)

| Dimension | Entscheidung |
|---|---|
| Oberfläche | gum-TUI (Charm) im Terminal — installiert |
| Bereiche | `.next`/`node_modules`, `pnpm store prune`, System-Caches, Docker |
| Automatik | launchd-Wächter, **täglich**, schwellwertbasiert; putzt sichere Kategorien still + Notification; Docker immer manuell |
| Auto-Aggressivität | „Mittel": Auto-Putz darf zusätzlich node_modules **inaktiver** Projekte löschen (>30 Tage); aktive bleiben unberührt |
| Schwelle | `THRESHOLD_GB=25` (frei) |
| Inaktiv ab | `INACTIVE_DAYS=30` |

## 3. Architektur

Kleine, klar abgegrenzte Module mit einheitlicher Cleaner-Schnittstelle.

```
~/Developer/cleanbuddy/
├── cleanbuddy.sh          # Einstieg: CLI-Args + Menü-Dispatch
├── cleanbuddy-watch.sh    # Wächter-Einstieg (launchd ruft das auf)
├── install.sh             # bin-Symlink + launchd-Plist installieren/entfernen
├── config.sh              # Defaults + lädt ~/.config/cleanbuddy/config
├── lib/
│   ├── ui.sh              # gum-Helfer: Header, Menü, Confirm, Spinner, Notification
│   ├── measure.sh         # Größen IMMER per `du`, freier Speicher, format_kb
│   ├── report.sh          # Balken + Top-N + Per-Projekt (aus cleanup.sh übernommen)
│   └── cleaners/
│       ├── developer.sh   # .next + node_modules (+ aktiv/inaktiv-Erkennung)
│       ├── pnpm.sh        # pnpm store prune
│       ├── caches.sh      # playwright/trivy/Xcode-DerivedData
│       └── docker.sh      # docker prune (nur manuell, mehrfach abgesichert)
├── tests/                 # bats (falls vorhanden) oder schlankes Harness + Stubs
├── docs/superpowers/specs/
└── com.codevena.cleanbuddy.watch.plist
```

### Einheitliche Cleaner-Schnittstelle

Jeder Cleaner ist eine Bash-Datei mit prefix-benannten Funktionen, damit der
Orchestrator alle gleich behandelt und jeder einzeln testbar ist:

- `<name>_scan` → schreibt Kandidaten je Zeile als `bytes \t pfad \t label`
  (löscht nichts). Größen via `du` (echte Blöcke).
- `<name>_clean <pfad…>` → löscht/führt aus, gibt freigewordene Bytes zurück.
- Attribute (Variablen/Funktionen):
  - `RISK` = `safe` | `guarded`
  - `AUTO` = `yes` | `no` (darf der Wächter das still tun?)

Der Orchestrator (`cleanbuddy.sh`) lädt Config, ruft `scan` aller aktivierten
Cleaner, baut die TUI, ruft `clean` für die Auswahl, zeigt Vorher/Nachher.

## 4. Ablauf

### Manuell (`cleanbuddy`)

Hauptmenü (gum):
`[ Frühjahrsputz (alles Sichere) ]` · `[ Auswählen… ]` · `[ Nur scannen ]` ·
`[ Docker… ]` · `[ Verlauf ]` · `[ Einstellungen ]`

1. Freien Speicher messen → farbiger Header (grün/gelb/rot je nach Schwelle).
2. Aktivierte Cleaner scannen → Kandidatenliste mit echten `du`-Größen.
3. gum-Checkboxen (`gum choose --no-limit`): sichere Kategorien vorausgewählt,
   Docker und aktive node_modules **nicht** vorausgewählt.
4. Vorschau (Dry-Run): exakt was gelöscht wird + geschätzter Gewinn.
5. `gum confirm` → Ausführung mit Fortschrittsanzeige pro Kategorie (`· <Kategorie> …`;
   die Cleaner sind In-Process-Bash-Funktionen, daher kein `gum spin` als Subprozess).
6. Ergebnis-Zusammenfassung („X GB frei gemacht, frei: 13 GB → 22 GB") +
   Eintrag in `history.log`.

### Automatisch (`cleanbuddy-watch`, launchd täglich)

1. Freien Speicher messen.
2. ≥ `THRESHOLD_GB` → still beenden (nur Log-Zeile „ok").
3. < `THRESHOLD_GB` → **nur AUTO-Kategorien** non-interaktiv putzen:
   `.next` + System-Caches + `pnpm prune` + node_modules **inaktiver** Projekte.
   Docker wird **nie** angefasst.
4. macOS-Notification (`osascript`): „🧹 Frühjahrsputz: 9 GB frei gemacht,
   jetzt 22 GB frei."
5. Eintrag in `history.log`.

## 5. „Inaktives Projekt" erkennen

Projekt = Top-Level-Ordner unter `BASE_DIR` (`~/Developer`).
**Inaktiv** = die jüngste Aktivität älter als `INACTIVE_DAYS` (Default 30). Um
nicht versehentlich node_modules eines Projekts zu löschen, an dem gerade
(uncommitted) gearbeitet wird, wird die Aktivität aus **mehreren Signalen**
gebildet und das **Maximum** genommen — inaktiv nur, wenn *alle* Signale alt sind:

- Git-Commit-Zeit (falls Repo): `git -C <proj> log -1 --format=%ct` (0 bei keinem Commit).
- mtime der zuletzt geänderten Quelldatei (find, ausgenommen `node_modules`,
  `.next`, `.git`) — fängt uncommittete Arbeit und Nicht-Git-Projekte ab.
- `last = max(commit_ct, file_mtime)`; inaktiv gdw. `last < jetzt − INACTIVE_DAYS`.

Aktive Projekte: node_modules werden **nie** automatisch gelöscht; in der TUI
sichtbar, mit `(aktiv)`-Markierung und nicht vorausgewählt.

**Laufzeit:** Das Tool läuft unter Homebrew-bash (`/opt/homebrew/bin/bash`, ≥ 4).
Das macOS-Standard-`/bin/bash` ist 3.2 (kein `declare -A`) — der launchd-Plist
ruft daher den per `command -v bash` aufgelösten Homebrew-bash auf, nie `/bin/bash`.

## 6. Sicherheit (hart eingebaut)

- **Immer `du`, nie `ls`** für Größen (Docker.raw: 460 GB scheinbar vs. 62 GB echt).
- **Nie ohne Vorschau + Bestätigung** löschen.
- Jeder Cleaner fasst nur seine eigenen, fest definierten Pfade an (Allowlist);
  nie etwas außerhalb `BASE_DIR` / der bekannten Cache-Pfade.
- **`rm -rf` nur mit Guard**: `[[ -n "$p" && -d "$p" ]]` — kein Löschen bei leerer
  oder ungesetzter Variable.
- **Docker**:
  - Daemon-Erreichbarkeit prüfen. macOS hat kein `timeout` → `gtimeout` falls
    vorhanden, sonst Background-und-Kill-Fallback. Daemon tot → Hinweis
    „Docker Desktop neu starten", Schritt überspringen.
  - `docker system prune -af` **ohne `--volumes`** (Volumes = DB-Daten).
  - Auto-Modus rührt Docker nie an; manuell braucht eine extra rote Bestätigung.
  - `Docker.raw` echtes Schrumpfen nicht skriptbar → Cleanbuddy zeigt nur den Weg
    (Docker Desktop → Settings → Troubleshoot → Clean/Purge data).
- **Lockfile** (`~/.config/cleanbuddy/.lock`), damit Wächter und manueller Lauf
  sich nicht überschneiden.
- `set -euo pipefail` in allen Skripten; `export LC_NUMERIC=C` für `bc`/`printf`.

## 7. Konfiguration — `~/.config/cleanbuddy/config`

```sh
THRESHOLD_GB=25
INACTIVE_DAYS=30
BASE_DIR="$HOME/Developer"
ENABLE_DEVELOPER=true
ENABLE_PNPM=true
ENABLE_CACHES=true
ENABLE_DOCKER=true
WATCH_HOUR=13            # launchd Uhrzeit
# AUTO-Kategorien (still durch den Wächter löschbar):
#   developer_next, caches, pnpm, developer_inactive_modules
```

`history.log` (gleicher Ordner): Zeitstempel, Modus, freigegebene Bytes,
frei-vorher/nachher. Speist „Letzter Putz: vor 3 Tagen, 9 GB" im Menü.

## 8. Installation

`install.sh`:
- `cleanbuddy`-Symlink nach `~/.local/bin` (PATH prüfen, sonst Hinweis).
- LaunchAgent-Plist nach `~/Library/LaunchAgents/com.codevena.cleanbuddy.watch.plist`,
  `StartCalendarInterval` täglich um `WATCH_HOUR`, ruft `cleanbuddy-watch` auf.
  `launchctl load`.
- Abhängigkeiten prüfen: `gum`, `osascript`, `bc` (alle vorhanden).

`cleanbuddy uninstall` (bzw. `install.sh --uninstall`): `launchctl unload`,
Plist + Symlink entfernen. Config/History bleiben erhalten.

## 9. Tests

`bats` falls vorhanden, sonst schlankes Harness. Externe Befehle (`docker`,
`pnpm`, `gum`, `osascript`) per PATH-Stubs gemockt. Schwerpunkte:

- `measure`: `format_kb`-Korrektheit; `du`-Messung auf Temp-Verzeichnis.
- `developer`: `scan` findet `.next`/`node_modules` im Fixture-Baum;
  aktiv/inaktiv-Erkennung (git-Commit-Zeit vs. `touch`); `clean` löscht nur die
  Zielordner.
- **Safety-Test**: `clean` verweigert leeren/ungesetzten Pfad und Pfade außerhalb
  `BASE_DIR`.
- `docker`: Dry-Run-Kommando enthält nie `--volumes`; Daemon-tot-Pfad behandelt.
- `watch`: unter Schwelle → nur AUTO-Kategorien; über Schwelle → No-Op.

## 10. Offene Punkte / bewusst ausgeklammert (YAGNI)

- Kein automatisches `Docker.raw`-Purge (nicht zuverlässig skriptbar).
- Kein Cloud-/Remote-Reporting, keine Web-GUI.
- Keine Wiederherstellung („Papierkorb") — alles Gelöschte regeneriert sich.
