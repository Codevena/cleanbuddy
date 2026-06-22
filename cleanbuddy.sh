#!/usr/bin/env bash
set -euo pipefail
(( ${BASH_VERSINFO[0]:-0} >= 4 )) || { echo "Cleanbuddy braucht bash >= 4 (brew install bash)"; exit 1; }
# Resolve symlinks so the installed ~/.local/bin/cleanbuddy symlink still locates lib/.
_SRC="${BASH_SOURCE[0]}"
while [[ -L "$_SRC" ]]; do
  _D="$(cd -P "$(dirname "$_SRC")" && pwd)"; _SRC="$(readlink "$_SRC")"
  [[ "$_SRC" != /* ]] && _SRC="$_D/$_SRC"
done
ROOT="$(cd -P "$(dirname "$_SRC")" && pwd)"
# shellcheck source=lib/measure.sh
source "$ROOT/lib/measure.sh"
# shellcheck source=lib/safety.sh
source "$ROOT/lib/safety.sh"
# shellcheck source=lib/report.sh
source "$ROOT/lib/report.sh"
# shellcheck source=lib/ui.sh
source "$ROOT/lib/ui.sh"
# shellcheck source=config.sh
source "$ROOT/config.sh"
# shellcheck source=lib/cleaners/developer.sh
source "$ROOT/lib/cleaners/developer.sh"
# shellcheck source=lib/cleaners/pnpm.sh
source "$ROOT/lib/cleaners/pnpm.sh"
# shellcheck source=lib/cleaners/caches.sh
source "$ROOT/lib/cleaners/caches.sh"
# shellcheck source=lib/cleaners/docker.sh
source "$ROOT/lib/cleaners/docker.sh"
# shellcheck source=lib/core.sh
source "$ROOT/lib/core.sh"
cb_load_config; cb_build_registry

_title_of() {
  local v t
  v="$(tr '[:lower:]' '[:upper:]' <<< "$1")_TITLE"
  t="$1"
  [[ -v "$v" ]] && t="${!v}"
  printf '%s' "$t"
}

# Run a destructive command holding the shared lock so a manual run and the
# launchd watcher never clean concurrently (spec Section 6).
_run_locked() { # cmd...
  # with_lock returns 75 ONLY when it could not acquire the lock; any other
  # non-zero is the command's own failure (don't mislabel it as "busy").
  local rc=0
  with_lock "$CB_LOCK_FILE" "$@" || rc=$?
  [[ "$rc" -eq 75 ]] && echo "⏳ Es läuft bereits ein Putz (Wächter aktiv?) — bitte gleich erneut versuchen."
  return 0
}

cmd_scan() {
  ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
  echo "🔍 Scanne $BASE_DIR … (kann ein paar Sekunden dauern)"
  local name
  for name in "${CB_CLEANERS[@]}"; do
    "${name}_scan" | render_candidates "$(_title_of "$name")" 10
    echo
  done
}

cmd_spring_clean() { # all AUTO-eligible: spinner scan -> preview -> confirm -> live per-item progress -> summary card
  local before after freed=0 preview est name kb path label flags itemfreed=0
  before="$(free_space_kb "$BASE_DIR")"
  ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
  # slow scan wrapped in a spinner; re-invoke self so gum spin can wrap a subprocess. Keep the cleaner name field.
  preview="$(ui_spin "🔍 Scanne $BASE_DIR …" "$ROOT/cleanbuddy.sh" --_scan-auto)"
  if [[ -z "$preview" ]]; then echo "Nichts Sicheres zu putzen 🎉"; return 0; fi
  printf '%s\n' "$preview" | awk -F'\t' '{print $2"\t"$3"\t"$4"\t"$5}' | render_candidates "Vorschau — wird geputzt" 15
  est="$(printf '%s\n' "$preview" | awk -F'\t' '{s+=$2} END{print s+0}')"
  printf '\nGeschätzter Gewinn: %s\n\n' "$(format_kb "$est")"
  ui_confirm "Frühjahrsputz starten?" || { echo "Abgebrochen."; return 0; }
  echo
  while IFS=$'\t' read -r name kb path label flags; do
    [[ -n "$name" ]] || continue
    printf '  🗑️  %-46s ' "${label:0:46}"
    itemfreed="$(cb_run "$name" "$path")"
    freed=$(( freed + itemfreed ))
    printf '✓ %s\n' "$(format_kb "$itemfreed")"
  done <<< "$preview"
  after="$(free_space_kb "$BASE_DIR")"
  cb_history_append "manual" "$freed" "$before" "$after"
  echo
  ui_summary "$(format_kb "$freed")" "$(format_kb "$before")" "$(format_kb "$after")"
}

cmd_select() { # interactive multi-select over all non-docker candidates
  ui_have_gum || { echo "Auswählen braucht gum."; return 0; }
  local lines chosen name path freed=0 before after idx row
  lines="$(cb_scan_all | grep -v $'\tdocker://' || true)"   # || true: empty scan must not trip set -e
  [[ -n "$lines" ]] || { echo "Nichts zu putzen."; return 0; }
  before="$(free_space_kb "$BASE_DIR")"
  # show "index  size  label"; map the chosen index back to name+path
  chosen="$(printf '%s\n' "$lines" | awk -F'\t' '{printf "%s\t%s  %s\n",NR,$2,$4}' \
    | gum choose --no-limit --header "Auswählen (Space) — Enter putzt" | cut -f1 || true)"
  [[ -n "$chosen" ]] || { echo "Nichts gewählt."; return 0; }
  while IFS= read -r idx; do
    [[ -n "$idx" ]] || continue
    row="$(printf '%s\n' "$lines" | sed -n "${idx}p")"
    name="$(printf '%s' "$row" | cut -f1)"; path="$(printf '%s' "$row" | cut -f3)"
    freed=$(( freed + $(cb_run "$name" "$path") ))
  done <<< "$chosen"
  after="$(free_space_kb "$BASE_DIR")"
  cb_history_append "manual" "$freed" "$before" "$after"
  printf '✅ %s frei gemacht.\n' "$(format_kb "$freed")"
}

cmd_docker() { # guarded: never auto, extra red confirm, no --volumes
  docker_daemon_ready || { echo "Docker-Daemon nicht erreichbar — bitte Docker Desktop starten."; return 0; }
  docker_scan | render_candidates "Docker" 5; echo
  ui_confirm_danger "docker system prune -af (ohne --volumes, Volumes/DB bleiben) ausführen?" || { echo "Abgebrochen."; return 0; }
  local freed
  # shellcheck disable=SC2119  # docker_clean takes no args in normal use
  freed="$(docker_clean)"
  printf '✅ Docker: %s zurückgewonnen.\n' "$(format_kb "$freed")"
  echo "Hinweis: Docker.raw schrumpft erst über Docker Desktop → Settings → Troubleshoot → Purge."
}

cmd_history() {
  [[ -f "$CB_HISTORY_FILE" ]] || { echo "Noch kein Verlauf."; return 0; }
  echo "Zeit                 Modus  Frei gemacht"
  awk -F'\t' '{printf "%s  %-5s  %s KB\n",$1,$2,$3}' "$CB_HISTORY_FILE" | tail -20
}

cmd_auto() { cb_run_auto >/dev/null; }   # CLI --auto: run the auto set, discard the KB total

cmd_settings() {
  echo "Config: $CB_CONFIG_FILE"
  printf 'THRESHOLD_GB=%s  INACTIVE_DAYS=%s  WATCH_HOUR=%s\n' "$THRESHOLD_GB" "$INACTIVE_DAYS" "$WATCH_HOUR"
  printf 'BASE_DIR=%s\n' "$BASE_DIR"
  printf 'ENABLE: developer=%s pnpm=%s caches=%s docker=%s\n' \
    "$ENABLE_DEVELOPER" "$ENABLE_PNPM" "$ENABLE_CACHES" "$ENABLE_DOCKER"
  echo "(Werte in $CB_CONFIG_FILE bearbeiten.)"
}

main_menu() {
  ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
  [[ -n "$(cb_history_last)" ]] && printf 'Letzter Putz: %s\n' "$(cb_history_last_human)"
  local choice
  if ui_have_gum; then
    choice="$(gum choose \
      "Frühjahrsputz (alles Sichere)" "Auswählen…" "Nur scannen" \
      "Docker…" "Verlauf" "Einstellungen" "Beenden")"
  else
    echo "1) Frühjahrsputz 2) Auswählen 3) Scannen 4) Docker 5) Verlauf 6) Einstellungen 7) Beenden"
    read -r choice
  fi
  case "$choice" in
    "Frühjahrsputz"*|1) _run_locked cmd_spring_clean ;;   # destructive -> locked
    "Auswählen"*|2)     _run_locked cmd_select ;;         # destructive -> locked
    "Nur scannen"|3)    cmd_scan ;;                        # read-only
    "Docker"*|4)        _run_locked cmd_docker ;;         # destructive -> locked
    "Verlauf"|5)        cmd_history ;;                     # read-only
    "Einstellungen"|6)  cmd_settings ;;                    # read-only
    *)                  echo "Tschüss 🧹" ;;
  esac
}

case "${1:-}" in
  --scan)              cmd_scan ;;                         # read-only, no lock
  --auto)              _run_locked cmd_auto; echo "auto done" ;;
  --_scan-auto)        cb_auto_scan | awk -F'\t' '$5 ~ /(^|,)auto(,|$)/' ;;
  uninstall|--uninstall) bash "$ROOT/install.sh" --uninstall ;;
  -h|--help)           echo "Usage: cleanbuddy [--scan|--auto|uninstall|--help]"
                       echo "(keine Args = interaktives Menü)" ;;
  "")                  main_menu ;;
  *)                   echo "Unknown option: $1" >&2; exit 1 ;;
esac
