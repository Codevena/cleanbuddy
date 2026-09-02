#!/usr/bin/env bash
# Watcher logic (no scheduling). SOURCE this file.
cb_watch_should_run() { # free_gb threshold_gb
  [[ "$1" -lt "$2" ]]
}

# true, wenn der letzte "auto"-Eintrag jünger als CB_WATCH_COOLDOWN_SEC (20 h) ist UND 0 KB freigab.
cb_watch_in_cooldown() {
  local line ts freed age now then
  [[ -f "$CB_HISTORY_FILE" ]] || return 1
  line="$(awk -F'\t' '$2=="auto"' "$CB_HISTORY_FILE" | tail -1)"
  [[ -n "$line" ]] || return 1
  ts="$(printf '%s' "$line" | cut -f1)"; freed="$(printf '%s' "$line" | cut -f3)"
  [[ "${freed:-1}" =~ ^[0-9]+$ && "$freed" -eq 0 ]] || return 1
  then="$(date -j -f '%Y-%m-%dT%H:%M:%S' "$ts" +%s 2>/dev/null)" || return 1
  now="$(date +%s)"; age=$((now - then))
  [[ "$age" -ge 0 && "$age" -lt "${CB_WATCH_COOLDOWN_SEC:-72000}" ]]
}
cb_watch_run() {
  local free_gb before after freed
  free_gb="$(free_space_gb "$BASE_DIR")"
  if ! cb_watch_should_run "$free_gb" "$THRESHOLD_GB"; then
    cb_history_append "skip" 0 "$(free_space_kb "$BASE_DIR")" "$(free_space_kb "$BASE_DIR")"
    return 0
  fi
  # Cooldown: hat der letzte Auto-Lauf (< 20 h) nichts freigemacht, gibt es nichts zu holen —
  # sonst liefe bei stündlichem Watcher unter der Schwelle jede Stunde die volle Cleaner-Suite.
  if cb_watch_in_cooldown; then
    cb_history_append "skip" 0 "$(free_space_kb "$BASE_DIR")" "$(free_space_kb "$BASE_DIR")"
    return 0
  fi
  before="$(free_space_kb "$BASE_DIR")"
  freed="$(cb_run_auto)"
  after="$(free_space_kb "$BASE_DIR")"
  cb_history_append "auto" "$freed" "$before" "$after"
  local free_after_gb; free_after_gb="$(free_space_gb "$BASE_DIR")"   # POST-cleanup value
  [[ "${freed:-0}" -gt 0 ]] || return 0   # nichts freigemacht → keine Benachrichtigung
  ui_notify "🧹 Cleanbuddy" "Spring clean: freed $(format_kb "$freed"), now ${free_after_gb} GB free."
}
