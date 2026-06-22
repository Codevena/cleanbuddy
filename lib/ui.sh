#!/usr/bin/env bash
# gum-based UI helpers + macOS notification. SOURCE this file.
ui_have_gum() { command -v gum >/dev/null 2>&1; }

ui_gauge() { # pct width -> bar string (colored, or plain when NO_COLOR)
  local pct="$1" width="$2"
  [[ "$pct"   =~ ^[0-9]+$ ]] || pct=0
  [[ "$width" =~ ^[0-9]+$ ]] || width=10
  local filled=$(( pct * width / 100 ))
  [[ "$filled" -gt "$width" ]] && filled="$width"
  local i bar=''
  for (( i = 0; i < width; i++ )); do
    if [[ "$i" -lt "$filled" ]]; then bar+='▓'; else bar+='░'; fi
  done
  # Color: GREEN < 70, YELLOW 70–89, RED >= 90
  if [[ -z "${NO_COLOR:-}" ]]; then
    local col reset='\033[0m'
    if   [[ "$pct" -lt 70 ]]; then col='\033[32m'
    elif [[ "$pct" -lt 90 ]]; then col='\033[33m'
    else                           col='\033[31m'
    fi
    printf '%b%s%b' "$col" "$bar" "$reset"
  else
    printf '%s' "$bar"
  fi
}

ui_header() { # free_gb threshold_gb
  local free="$1" thr="$2" color=46
  [[ "$free" -lt "$thr" ]] && color=196
  local total pct gauge
  total="$(disk_total_gb "${BASE_DIR:-$HOME}")"
  pct="$(disk_used_pct "${BASE_DIR:-$HOME}")"
  gauge="$(NO_COLOR="${NO_COLOR:-}" ui_gauge "$pct" 20)"
  local info1="Disk: ${free} GB free of ${total} GB   (${pct}% used)"
  local info2="Auto-clean triggers below ${thr} GB free"
  local gauge_line="${pct}% used  ${gauge}"
  if ui_have_gum; then
    gum style --border rounded --padding "0 2" --foreground "$color" "🧹 Cleanbuddy"
    printf '  %s\n' "$info1"
    printf '  %s\n' "$info2"
    printf '  %s\n' "$gauge_line"
  else
    printf '== 🧹 Cleanbuddy — %s ==\n' "$info1"
    printf '  %s\n' "$info2"
    printf '  %s\n' "$gauge_line"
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

ui_spin() { # title cmd...  — run cmd with a gum spinner (stdout passes through), or a plain notice without gum
  local title="$1"; shift
  if ui_have_gum; then
    gum spin --spinner dot --title "$title" --show-output -- "$@"
  else
    printf '%s\n' "$title" >&2
    "$@"
  fi
}

ui_summary() { # freed_human before_human after_human
  local msg="✅ Freed $1     $2 → $3 free"
  if ui_have_gum; then
    gum style --border rounded --padding "0 2" --foreground 46 "$msg"
  else
    printf '%s\n' "$msg"
  fi
}
