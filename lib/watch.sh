#!/usr/bin/env bash
# Watcher logic (no scheduling). SOURCE this file.
cb_watch_should_run() { # free_gb threshold_gb
  [[ "$1" -lt "$2" ]]
}

cb_watch_run() {
  local free_gb before after freed
  free_gb="$(free_space_gb "$BASE_DIR")"
  if ! cb_watch_should_run "$free_gb" "$THRESHOLD_GB"; then
    cb_history_append "skip" 0 "$(free_space_kb "$BASE_DIR")" "$(free_space_kb "$BASE_DIR")"
    return 0
  fi
  before="$(free_space_kb "$BASE_DIR")"
  freed="$(cb_run_auto)"
  after="$(free_space_kb "$BASE_DIR")"
  cb_history_append "auto" "$freed" "$before" "$after"
  local free_after_gb; free_after_gb="$(free_space_gb "$BASE_DIR")"   # POST-cleanup value
  ui_notify "🧹 Cleanbuddy" "Frühjahrsputz: $(format_kb "$freed") frei gemacht, jetzt ${free_after_gb} GB frei."
}
