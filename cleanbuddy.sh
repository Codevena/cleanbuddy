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

cmd_spring_clean() { # all AUTO-eligible: live counter scan -> preview -> confirm -> live per-item progress -> summary card
  local before after freed=0 preview est name kb path label flags itemfreed=0
  before="$(free_space_kb "$BASE_DIR")"
  ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
  # Use progress variant so the user sees a live counter on stderr while stdout carries candidates.
  preview="$("$ROOT/cleanbuddy.sh" --_scan-auto-progress 2>/dev/null)"
  printf '\n' >&2   # finish the \r counter line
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

_history_relative_time() { # ISO-timestamp -> relative string
  local ts="$1" when now days hours
  when="$(date -j -f '%Y-%m-%dT%H:%M:%S' "$ts" +%s 2>/dev/null || echo 0)"
  now="$(date +%s)"
  if [[ "$when" -eq 0 ]]; then printf '%s' "$ts"; return 0; fi
  days=$(( (now - when) / 86400 ))
  hours=$(( (now - when) / 3600 ))
  if   [[ "$days" -ge 2 ]];  then printf 'vor %d Tagen' "$days"
  elif [[ "$days" -eq 1 ]];  then printf 'gestern'
  elif [[ "$hours" -ge 1 ]]; then printf 'vor %d Std.' "$hours"
  else                             printf 'gerade eben'
  fi
}

# Pure renderer: reads a history file path, prints the formatted block to stdout.
# Extracted from cmd_history so it is unit-testable (no gum, no global state).
# Uses `tail -r` (macOS-native; `tac` does NOT exist on macOS) to reverse newest-first.
cb_history_render() { # history_file
  local file="$1" lines ts mode freed_kb before_kb after_kb
  lines="$(tail -15 "$file" | awk 'NF>0' | tail -r)"
  while IFS=$'\t' read -r ts mode freed_kb before_kb after_kb; do
    [[ -n "$ts" ]] || continue
    local icon rel freed_h before_h after_h
    case "$mode" in
      auto)   icon='🤖' ;;
      manual) icon='🧹' ;;
      skip)   icon='💤' ;;
      *)      icon='❓' ;;
    esac
    rel="$(_history_relative_time "$ts")"
    freed_h="$(format_kb "${freed_kb:-0}")"
    before_h="$(format_kb "${before_kb:-0}")"
    after_h="$(format_kb "${after_kb:-0}")"
    printf '%s %-16s  %-8s  (%s → %s)\n' "$icon" "$rel" "$freed_h" "$before_h" "$after_h"
  done <<< "$lines"
}

cmd_history() {
  [[ -f "$CB_HISTORY_FILE" ]] || { echo "Noch kein Verlauf."; return 0; }
  local out
  out="$(cb_history_render "$CB_HISTORY_FILE")"
  if ui_have_gum; then
    gum style --border rounded --padding "0 1" --foreground 250 "$out"
  else
    printf '%s\n' "$out"
  fi
}

cmd_auto() { cb_run_auto >/dev/null; }   # CLI --auto: run the auto set, discard the KB total

_settings_dump() {
  echo "Config: $CB_CONFIG_FILE"
  printf 'THRESHOLD_GB=%s  INACTIVE_DAYS=%s  WATCH_HOUR=%s\n' "$THRESHOLD_GB" "$INACTIVE_DAYS" "$WATCH_HOUR"
  printf 'BASE_DIR=%s\n' "$BASE_DIR"
  printf 'ENABLE: developer=%s pnpm=%s caches=%s docker=%s\n' \
    "$ENABLE_DEVELOPER" "$ENABLE_PNPM" "$ENABLE_CACHES" "$ENABLE_DOCKER"
}

_settings_toggle() { # varname
  local v="$1"
  if [[ "${!v}" == "true" ]]; then printf -v "$v" '%s' "false"
  else                              printf -v "$v" '%s' "true"; fi
}

_settings_edit_numeric() { # varname label [max]
  local v="$1" lbl="$2" max="${3:-}" cur new
  cur="${!v}"
  # `|| true`: gum input returns 130 on Esc; without this the assignment trips set -e.
  new="$(gum input --prompt "$lbl: " --value "$cur")" || true
  # Empty (Esc/cancel) => silently do nothing, keep the current value.
  [[ -n "$new" ]] || return 1
  if [[ ! "$new" =~ ^[0-9]+$ ]]; then
    printf 'Ungültig: "%s" ist keine nicht-negative Ganzzahl.\n' "$new" >&2
    return 1
  fi
  if [[ -n "$max" && "$new" -gt "$max" ]]; then
    printf 'Ungültig: "%s" muss zwischen 0 und %s liegen.\n' "$new" "$max" >&2
    return 1
  fi
  printf -v "$v" '%s' "$new"
  return 0
}

cmd_settings() {
  if ! ui_have_gum; then
    _settings_dump
    echo "(Werte in $CB_CONFIG_FILE bearbeiten.)"
    return 0
  fi
  while true; do
    _settings_dump
    local choice
    # `|| true`: gum choose returns 130 on Esc; without this it would trip set -e.
    choice="$(gum choose \
      "THRESHOLD_GB (${THRESHOLD_GB})" \
      "INACTIVE_DAYS (${INACTIVE_DAYS})" \
      "WATCH_HOUR (${WATCH_HOUR})" \
      "ENABLE_DEVELOPER (${ENABLE_DEVELOPER})" \
      "ENABLE_PNPM (${ENABLE_PNPM})" \
      "ENABLE_CACHES (${ENABLE_CACHES})" \
      "ENABLE_DOCKER (${ENABLE_DOCKER})" \
      "Zurück")" || true
    # Empty (Esc) => exit the settings loop cleanly.
    [[ -n "$choice" ]] || break
    case "$choice" in
      THRESHOLD_GB*)    _settings_edit_numeric THRESHOLD_GB   "THRESHOLD_GB"   && cb_save_config && cb_load_config ;;
      INACTIVE_DAYS*)   _settings_edit_numeric INACTIVE_DAYS  "INACTIVE_DAYS"  && cb_save_config && cb_load_config ;;
      WATCH_HOUR*)
        if _settings_edit_numeric WATCH_HOUR "WATCH_HOUR (0-23)" 23; then
          cb_save_config && cb_load_config
          printf '💡 Hinweis: ./install.sh erneut ausführen, um die neue Uhrzeit für den Wächter zu übernehmen.\n'
        fi
        ;;
      ENABLE_DEVELOPER*) _settings_toggle ENABLE_DEVELOPER; cb_save_config && cb_load_config ;;
      ENABLE_PNPM*)      _settings_toggle ENABLE_PNPM;      cb_save_config && cb_load_config ;;
      ENABLE_CACHES*)    _settings_toggle ENABLE_CACHES;    cb_save_config && cb_load_config ;;
      ENABLE_DOCKER*)    _settings_toggle ENABLE_DOCKER;    cb_save_config && cb_load_config ;;
      *)                 break ;;
    esac
  done
}

main_menu() {
  ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
  [[ -n "$(cb_history_last)" ]] && printf 'Letzter Putz: %s\n' "$(cb_history_last_human)"
  local choice
  if ui_have_gum; then
    # `|| true`: gum choose returns 130 on Esc; treat as "Beenden" via the empty default.
    choice="$(gum choose \
      "Frühjahrsputz (alles Sichere)" "Auswählen…" "Nur scannen" \
      "Docker…" "Verlauf" "Einstellungen" "Beenden")" || true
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

_scan_auto_with_progress() {
  # Collect all auto-eligible lines first (fast inner scan); count total projects.
  local all_lines total_lines i=0 name kb path label flags
  all_lines="$(cb_auto_scan | awk -F'\t' '$5 ~ /(^|,)auto(,|$)/')"
  [[ -n "$all_lines" ]] || return 0
  total_lines="$(printf '%s\n' "$all_lines" | wc -l | tr -d ' ')"
  while IFS=$'\t' read -r name kb path label flags; do
    i=$(( i + 1 ))
    # Live counter to stderr — \r overwrites the same terminal line
    printf '\r🔍 Scanne … [%d/%d] %-40s' "$i" "$total_lines" "${label:0:40}" >&2
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$kb" "$path" "$label" "$flags"
  done <<< "$all_lines"
}

case "${1:-}" in
  --scan)              cmd_scan ;;                         # read-only, no lock
  --auto)              _run_locked cmd_auto; echo "auto done" ;;
  --_scan-auto)        cb_auto_scan | awk -F'\t' '$5 ~ /(^|,)auto(,|$)/' ;;
  --_scan-auto-progress) _scan_auto_with_progress ;;
  --_history)          cmd_history ;;                       # read-only; hidden, for tests/automation
  uninstall|--uninstall) bash "$ROOT/install.sh" --uninstall ;;
  -h|--help)           echo "Usage: cleanbuddy [--scan|--auto|uninstall|--help]"
                       echo "(keine Args = interaktives Menü)" ;;
  "")                  main_menu ;;
  *)                   echo "Unknown option: $1" >&2; exit 1 ;;
esac
