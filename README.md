# 🧹 Cleanbuddy

Schickes Bash-Aufräum-Tool für den Mac: gum-TUI für manuelles Putzen plus
launchd-Wächter für den automatischen „Frühjahrsputz". Löscht nur Wegwerf-Daten
(`.next`, inaktive `node_modules`, `pnpm`-Store, System-Caches, Docker-Prune) —
nie Quellcode, Git, `.env` oder Docker-Volumes.

Supersedes the older `~/Developer/cleanup.sh` — the same cleanup logic now lives
in proper modules under `lib/`, with a safe-delete guard, tests, and a daily watcher.

## Nutzung
```bash
./cleanbuddy.sh            # interaktives Menü
./cleanbuddy.sh --scan     # nur anzeigen, was Platz frisst
./cleanbuddy.sh --auto     # sichere Kategorien still aufräumen
./install.sh               # bin-Symlink + täglicher Wächter (launchd)
./install.sh --uninstall   # Wächter entfernen
```

## Sicherheit
- Größen via `du` (echte Blöcke), nie `ls` (Sparse-Dateien wie `Docker.raw`).
- Löschen nur über `safe_rm` (Allowlist von Wurzelpfaden, kein `..`, nie eine Wurzel selbst).
- Docker: nur manuell, `prune` **ohne** `--volumes`. `Docker.raw` schrumpfen:
  Docker Desktop → Settings → Troubleshoot → Clean/Purge data.

## Tests
```bash
bash tests/run.sh          # pure-Bash Harness, keine Abhängigkeiten
```

## Konfiguration
`~/.config/cleanbuddy/config` — `THRESHOLD_GB`, `INACTIVE_DAYS`, `BASE_DIR`,
`WATCH_HOUR`, `ENABLE_*`.
