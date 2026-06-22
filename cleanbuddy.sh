#!/usr/bin/env bash
set -euo pipefail
(( ${BASH_VERSINFO[0]:-0} >= 4 )) || { echo "Cleanbuddy needs bash >= 4 (brew install bash)"; exit 1; }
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
  [[ "$rc" -eq 75 ]] && echo "⏳ A clean is already running (watcher?) — try again shortly."
  return 0
}

cmd_scan() {
  ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
  echo "🔍 Scanning $BASE_DIR … (may take a few seconds)"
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
  # Wrap the (potentially slow, cold-cache) scan in a gum spinner so the user
  # always sees activity instead of a frozen screen.
  preview="$(ui_spin "🔍 Scanning $BASE_DIR … (may take a few seconds)" "$ROOT/cleanbuddy.sh" --_scan-auto)"
  if [[ -z "$preview" ]]; then echo "Nothing safe to clean 🎉"; return 0; fi
  printf '%s\n' "$preview" | awk -F'\t' '{print $2"\t"$3"\t"$4"\t"$5}' | render_candidates "Preview — will be cleaned" 15
  est="$(printf '%s\n' "$preview" | awk -F'\t' '{s+=$2} END{print s+0}')"
  printf '\nEstimated reclaim: %s\n\n' "$(format_kb "$est")"
  ui_confirm "Start cleaning?" || { echo "Cancelled."; return 0; }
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
  ui_have_gum || { echo "Select requires gum."; return 0; }
  local lines chosen name path freed=0 before after idx row
  lines="$(cb_scan_all | grep -v $'\tdocker://' || true)"   # || true: empty scan must not trip set -e
  [[ -n "$lines" ]] || { echo "Nothing to clean."; return 0; }
  before="$(free_space_kb "$BASE_DIR")"
  # show "index  size  label"; map the chosen index back to name+path
  chosen="$(printf '%s\n' "$lines" | awk -F'\t' '{printf "%s\t%s  %s\n",NR,$2,$4}' \
    | gum choose --no-limit --header "Select (Space) — Enter cleans" | cut -f1 || true)"
  [[ -n "$chosen" ]] || { echo "Nothing selected."; return 0; }
  while IFS= read -r idx; do
    [[ -n "$idx" ]] || continue
    row="$(printf '%s\n' "$lines" | sed -n "${idx}p")"
    name="$(printf '%s' "$row" | cut -f1)"; path="$(printf '%s' "$row" | cut -f3)"
    freed=$(( freed + $(cb_run "$name" "$path") ))
  done <<< "$chosen"
  after="$(free_space_kb "$BASE_DIR")"
  cb_history_append "manual" "$freed" "$before" "$after"
  printf '✅ Freed %s.\n' "$(format_kb "$freed")"
}

cmd_docker() { # guarded: never auto, extra red confirm, no --volumes
  docker_daemon_ready || { echo "Docker daemon not reachable — please start Docker Desktop."; return 0; }
  docker_scan | render_candidates "Docker" 5; echo
  ui_confirm_danger "Run docker system prune -af (no --volumes — your volumes/DB stay)?" || { echo "Cancelled."; return 0; }
  local freed
  # shellcheck disable=SC2119  # docker_clean takes no args in normal use
  freed="$(docker_clean)"
  printf '✅ Docker: reclaimed %s.\n' "$(format_kb "$freed")"
  echo "Note: Docker.raw only shrinks via Docker Desktop → Settings → Troubleshoot → Purge."
}

_history_relative_time() { # ISO-timestamp -> relative string
  local ts="$1" when now days hours
  when="$(date -j -f '%Y-%m-%dT%H:%M:%S' "$ts" +%s 2>/dev/null || echo 0)"
  now="$(date +%s)"
  if [[ "$when" -eq 0 ]]; then printf '%s' "$ts"; return 0; fi
  days=$(( (now - when) / 86400 ))
  hours=$(( (now - when) / 3600 ))
  if   [[ "$days" -ge 2 ]];  then printf '%d days ago' "$days"
  elif [[ "$days" -eq 1 ]];  then printf 'yesterday'
  elif [[ "$hours" -ge 1 ]]; then printf '%dh ago' "$hours"
  else                             printf 'just now'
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
  [[ -f "$CB_HISTORY_FILE" ]] || { echo "No history yet."; return 0; }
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
    printf 'Invalid: "%s" is not a non-negative integer.\n' "$new" >&2
    return 1
  fi
  if [[ -n "$max" && "$new" -gt "$max" ]]; then
    printf 'Invalid: "%s" must be between 0 and %s.\n' "$new" "$max" >&2
    return 1
  fi
  printf -v "$v" '%s' "$new"
  return 0
}

cmd_settings() {
  if ! ui_have_gum; then
    _settings_dump
    echo "(Edit values in $CB_CONFIG_FILE.)"
    return 0
  fi
  while true; do
    _settings_dump
    local choice
    # `|| true`: gum choose returns 130 on Esc; without this it would trip set -e.
    choice="$(gum choose \
      "Threshold — auto-clean when free space drops below this (currently ${THRESHOLD_GB} GB)" \
      "Inactive days — a project untouched this long counts as inactive (currently ${INACTIVE_DAYS})" \
      "Watcher hour — daily auto-clean check, 0–23 (currently ${WATCH_HOUR})" \
      "Developer cleaner (.next + node_modules) — currently ${ENABLE_DEVELOPER}" \
      "pnpm store cleaner — currently ${ENABLE_PNPM}" \
      "System caches cleaner — currently ${ENABLE_CACHES}" \
      "Docker cleaner — currently ${ENABLE_DOCKER}" \
      "Back")" || true
    # Empty (Esc) => exit the settings loop cleanly.
    [[ -n "$choice" ]] || break
    case "$choice" in
      Threshold*)    _settings_edit_numeric THRESHOLD_GB   "Threshold (GB)"   && cb_save_config && cb_load_config ;;
      Inactive*)     _settings_edit_numeric INACTIVE_DAYS  "Inactive days"    && cb_save_config && cb_load_config ;;
      Watcher*)
        if _settings_edit_numeric WATCH_HOUR "Watcher hour (0-23)" 23; then
          cb_save_config && cb_load_config
          printf '💡 Note: re-run ./install.sh to apply the new watcher hour.\n'
        fi
        ;;
      Developer*)    _settings_toggle ENABLE_DEVELOPER; cb_save_config && cb_load_config ;;
      pnpm*)         _settings_toggle ENABLE_PNPM;      cb_save_config && cb_load_config ;;
      System*)       _settings_toggle ENABLE_CACHES;    cb_save_config && cb_load_config ;;
      Docker*)       _settings_toggle ENABLE_DOCKER;    cb_save_config && cb_load_config ;;
      *)             break ;;
    esac
  done
}

main_menu() {
  # Loop: after each action, return to a freshly-drawn menu until the user quits.
  local choice
  while true; do
    ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
    [[ -n "$(cb_history_last)" ]] && printf 'Last clean: %s\n' "$(cb_history_last_human)"
    if ui_have_gum; then
      # `|| true`: gum choose returns 130 on Esc; treated as "Quit" via the empty default.
      choice="$(gum choose \
        "Spring Clean — everything safe" "Select…" "Scan only" \
        "Docker…" "History" "Settings" "Quit")" || true
    else
      echo "1) Spring Clean 2) Select 3) Scan 4) Docker 5) History 6) Settings 7) Quit"
      read -r choice || true   # EOF -> empty choice -> Quit (don't trip set -e in the loop)
    fi
    case "$choice" in
      "Spring Clean"*|1) _run_locked cmd_spring_clean ;;   # destructive -> locked
      "Select"*|2)       _run_locked cmd_select ;;         # destructive -> locked
      "Scan only"|3)     cmd_scan ;;                        # read-only
      "Docker"*|4)       _run_locked cmd_docker ;;         # destructive -> locked
      "History"|5)       cmd_history ;;                     # read-only
      "Settings"|6)      cmd_settings; continue ;;          # has its own loop -> straight back, no pause
      *)                 echo "Bye 🧹"; return 0 ;;         # Quit / Esc / unknown -> leave
    esac
    # Pause so the result stays readable, then loop back to a fresh menu.
    printf '\n'
    read -r -p "↵ Press Enter to return to the menu… " || true
  done
}


case "${1:-}" in
  --scan)              cmd_scan ;;                         # read-only, no lock
  --auto)              _run_locked cmd_auto; echo "auto done" ;;
  --_scan-auto)        cb_auto_scan | awk -F'\t' '$5 ~ /(^|,)auto(,|$)/' ;;
  --_history)          cmd_history ;;                       # read-only; hidden, for tests/automation
  uninstall|--uninstall) bash "$ROOT/install.sh" --uninstall ;;
  -h|--help)           echo "Usage: cleanbuddy [--scan|--auto|uninstall|--help]"
                       echo "(no args = interactive menu)" ;;
  "")                  main_menu ;;
  *)                   echo "Unknown option: $1" >&2; exit 1 ;;
esac
