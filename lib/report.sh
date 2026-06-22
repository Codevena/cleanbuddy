#!/usr/bin/env bash
# Presentation helpers. SOURCE this file. Depends on measure.sh (format_kb).
export LC_NUMERIC=C

# ANSI color helpers — all output suppressed when NO_COLOR is set.
_ansi() { [[ -z "${NO_COLOR:-}" ]] && printf '%b' "$1" || true; }
_GREEN='\033[32m'
_YELLOW='\033[33m'
_RED='\033[31m'
_RESET='\033[0m'

_row_color() { # flags -> ANSI escape string (or empty when NO_COLOR)
  local flags="$1"
  if   [[ ",$flags," == *",auto,"*    ]]; then _ansi "$_GREEN"
  elif [[ ",$flags," == *",guarded,"* ]]; then _ansi "$_RED"
  else                                         _ansi "$_YELLOW"
  fi
}

bar() { # val max [width]
  local val="$1" max="$2" width="${3:-20}" filled i out=''
  [[ "$max" -gt 0 ]] || return 0
  filled=$(( val * width / max ))
  [[ "$filled" -eq 0 && "$val" -gt 0 ]] && filled=1
  for (( i = 0; i < filled; i++ )); do out+='█'; done   # pure bash, no seq
  printf '%s' "$out"
}

sum_kb() { # stdin: candidate lines -> total KB
  awk -F'\t' '{s+=$1} END {print s+0}'
}

render_candidates() { # title [top_n]   (stdin: candidate lines)
  local title="$1" top_n="${2:-15}"
  local sorted; sorted="$(sort -t$'\t' -k1,1 -rn)"
  [[ -n "$sorted" ]] || { printf '%s — nichts gefunden\n' "$title"; return 0; }
  local total max
  total="$(printf '%s\n' "$sorted" | sum_kb)"
  max="$(printf '%s\n' "$sorted" | head -1 | cut -f1)"
  printf '%s — %s gesamt\n' "$title" "$(format_kb "$total")"
  # Legend line
  if [[ -z "${NO_COLOR:-}" ]]; then
    printf '  %b●%b sicher  %b●%b manuell  %b●%b Docker\n' \
      "$_GREEN" "$_RESET" "$_YELLOW" "$_RESET" "$_RED" "$_RESET"
  fi
  local shown=0 rest_kb=0 rest_n=0 kb _path label flags
  while IFS=$'\t' read -r kb _path label flags; do
    if [[ "$shown" -lt "$top_n" ]]; then
      local col reset
      col="$(_row_color "$flags")"
      reset="$(_ansi "$_RESET")"
      printf '  %s%-8s %-34s %s%s\n' "$col" "$(format_kb "$kb")" "$label" "$(bar "$kb" "$max")" "$reset"
      shown=$((shown + 1))
    else
      rest_kb=$((rest_kb + kb)); rest_n=$((rest_n + 1))
    fi
  done <<< "$sorted"
  if [[ "$rest_n" -gt 0 ]]; then
    printf '  ... und %d weitere (%s)\n' "$rest_n" "$(format_kb "$rest_kb")"
  fi
}
