#!/usr/bin/env bash
# Size & free-space measurement. SOURCE this file. All sizes are KB (du -sk).
export LC_NUMERIC=C

format_kb() { # kb -> human
  local kb="$1"
  if [[ "$kb" -ge 1048576 ]]; then printf '%.1fG' "$(echo "scale=1; $kb/1048576" | bc)"
  elif [[ "$kb" -ge 1024 ]]; then printf '%.0fM' "$(echo "scale=0; $kb/1024" | bc)"
  else printf '%dK' "$kb"; fi
}

dir_size_kb() { # path -> KB (always numeric, always exit 0)
  # `du` often exits non-zero on permission-denied subdirs while still printing a
  # usable total; we tolerate that so a sourced caller under `set -e` never crashes.
  local p="$1" kb
  [[ -e "$p" ]] || { echo 0; return 0; }
  kb="$(du -sk "$p" 2>/dev/null | cut -f1)"
  [[ "$kb" =~ ^[0-9]+$ ]] || kb=0
  echo "$kb"
}

free_space_kb() { # [path] -> KB available (always numeric, always exit 0)
  # -P (POSIX) forces one line per entry; col 4 = Available KB. Avoids wrapping
  # on long device names that would break NR==2/$4 parsing.
  local p="${1:-$HOME}" kb
  kb="$(df -Pk "$p" 2>/dev/null | awk 'NR==2 {print $4}')"
  [[ "$kb" =~ ^[0-9]+$ ]] || kb=0
  echo "$kb"
}

free_space_gb() { # [path] -> integer GB
  local kb; kb="$(free_space_kb "${1:-$HOME}")"
  [[ "$kb" =~ ^[0-9]+$ ]] || kb=0   # guard empty -> no "operand expected" arithmetic error
  echo $(( kb / 1048576 ))
}

disk_total_gb() { # [path] -> integer GB total of the volume (always numeric, always exit 0)
  local p="${1:-$HOME}" kb
  kb="$(df -Pk "$p" 2>/dev/null | awk 'NR==2 {print $2}')"
  [[ "$kb" =~ ^[0-9]+$ ]] || kb=0
  echo $(( kb / 1048576 ))
}

parallel_du_kb() { # reads NUL-delimited paths on stdin -> "kb<TAB>path" lines, in parallel, numeric-guarded
  xargs -0 -P 8 -n 1 du -sk 2>/dev/null | awk -F'\t' 'NF>=2 && $1 ~ /^[0-9]+$/ {print}'
}

disk_used_pct() { # [path] -> integer 0-100 (always numeric, always exit 0)
  # df -Pk: col3 = Used KB, col4 = Available KB; pct = used / (used + avail) * 100
  local p="${1:-/}" used avail total pct
  read -r used avail < <(df -Pk "$p" 2>/dev/null | awk 'NR==2 {print $3, $4}')
  [[ "$used"  =~ ^[0-9]+$ ]] || used=0
  [[ "$avail" =~ ^[0-9]+$ ]] || avail=0
  total=$(( used + avail ))
  if [[ "$total" -eq 0 ]]; then echo 0; return 0; fi
  pct=$(( used * 100 / total ))
  echo "$pct"
}
