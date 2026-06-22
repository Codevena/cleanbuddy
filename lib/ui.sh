#!/usr/bin/env bash
# gum-based UI helpers + macOS notification. SOURCE this file.
ui_have_gum() { command -v gum >/dev/null 2>&1; }

ui_header() { # free_gb threshold_gb
  local free="$1" thr="$2" color=46 text
  [[ "$free" -lt "$thr" ]] && color=196
  text="🧹 Cleanbuddy   —   Frei: ${free} GB / Schwelle: ${thr} GB"
  if ui_have_gum; then
    gum style --border rounded --padding "0 2" --foreground "$color" "$text"
  else
    printf '== %s ==\n' "$text"
  fi
}

ui_notify() { # title message
  local title="$1" msg="$2" script
  script="display notification \"${msg//\"/\\\"}\" with title \"${title//\"/\\\"}\""
  if [[ "${CB_NOTIFY_DRYRUN:-0}" == "1" ]]; then printf '%s\n' "$script"; return 0; fi
  command -v osascript >/dev/null 2>&1 && osascript -e "$script" >/dev/null 2>&1 || true
}

ui_confirm() { # prompt
  if ui_have_gum; then gum confirm "$1"; else read -r -p "$1 [y/N] " a; [[ "$a" == y || "$a" == Y ]]; fi
}

ui_confirm_danger() { # prompt (extra emphasis)
  if ui_have_gum; then gum confirm --prompt.foreground 196 "⚠️  $1"; else read -r -p "⚠️  $1 [y/N] " a; [[ "$a" == y || "$a" == Y ]]; fi
}
