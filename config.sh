#!/usr/bin/env bash
# Config + history state. SOURCE this file, then call cb_load_config.

cb_load_config() {
  # These eight are public-API globals consumed by the sourced cleaner modules,
  # not by this file — so SC2034 ("appears unused") is a false positive here.
  # The disable is scoped to exactly this assignment block via a single grouping
  # so it cannot leak to the history helpers below (whose locals stay protected).
  # shellcheck disable=SC2034
  {
    THRESHOLD_GB=25
    INACTIVE_DAYS=30
    BASE_DIR="$HOME/Developer"
    WATCH_HOUR=13
    WATCH_INTERVAL=""   # Sekunden; gesetzt (>0) ersetzt den Kalender-Zeitplan durch StartInterval
    WATCH_WRAPPER=""    # optionales Präfix für ProgramArguments, z. B. "/Users/x/.local/bin/hb mac-cleanbuddy-watch --"
    ENABLE_DEVELOPER=true
    ENABLE_PNPM=true
    ENABLE_CACHES=true
    ENABLE_DOCKER=true
  }

  CB_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/cleanbuddy"
  CB_CONFIG_FILE="$CB_CONFIG_DIR/config"
  CB_HISTORY_FILE="$CB_CONFIG_DIR/history.log"
  # shellcheck disable=SC2034  # public-API global consumed by safety.sh / sourced cleaners
  CB_LOCK_FILE="$CB_CONFIG_DIR/.lock"
  mkdir -p "$CB_CONFIG_DIR"

  if [[ -f "$CB_CONFIG_FILE" ]]; then
    # The config is a sourced shell file (by design). Source it only if it is
    # owned by us AND not group/world-writable — otherwise another user could
    # inject code that runs as us.
    local perm; perm="$(stat -f '%Lp' "$CB_CONFIG_FILE" 2>/dev/null || echo 600)"
    if [[ ! -O "$CB_CONFIG_FILE" ]]; then
      echo "cleanbuddy: $CB_CONFIG_FILE is not owned by you — ignored." >&2
    elif [[ "${perm: -1}" =~ [2367] || "${perm: -2:1}" =~ [2367] ]]; then
      echo "cleanbuddy: $CB_CONFIG_FILE is group/world-writable — ignored (chmod 600)." >&2
    else
      # shellcheck disable=SC1090
      source "$CB_CONFIG_FILE"
    fi
  fi

  # Normalize BASE_DIR (strip trailing slashes) so `dirname` comparisons such as
  # the orphan-node_modules check `[[ $proj == $BASE_DIR ]]` are stable.
  while [[ "$BASE_DIR" == */ && "$BASE_DIR" != "/" ]]; do BASE_DIR="${BASE_DIR%/}"; done

  # Deletion is only ever allowed strictly UNDER these roots (never a root itself).
  # Xcode root is the PARENT of DerivedData so that DerivedData — a deletion
  # target — is a child and therefore deletable.
  # shellcheck disable=SC2034  # public-API global consumed by safety.sh / sourced cleaners
  CB_ALLOWED_ROOTS=(
    "$BASE_DIR"
    "$HOME/Library/Caches"
    "$HOME/Library/Developer/Xcode"
  )
}

cb_save_config() {
  # Write all known keys to $CB_CONFIG_FILE and set mode 600.
  # Every value is double-quoted so a BASE_DIR containing spaces (e.g.
  # "/Users/John Smith/Developer") survives the re-source in cb_load_config.
  mkdir -p "$CB_CONFIG_DIR"
  cat > "$CB_CONFIG_FILE" <<EOF
THRESHOLD_GB="${THRESHOLD_GB}"
INACTIVE_DAYS="${INACTIVE_DAYS}"
BASE_DIR="${BASE_DIR}"
WATCH_HOUR="${WATCH_HOUR}"
WATCH_INTERVAL="${WATCH_INTERVAL:-}"
WATCH_WRAPPER="${WATCH_WRAPPER:-}"
ENABLE_DEVELOPER="${ENABLE_DEVELOPER}"
ENABLE_PNPM="${ENABLE_PNPM}"
ENABLE_CACHES="${ENABLE_CACHES}"
ENABLE_DOCKER="${ENABLE_DOCKER}"
EOF
  chmod 600 "$CB_CONFIG_FILE"
}

cb_history_append() { # mode freed_kb before_kb after_kb
  printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "$1" "$2" "$3" "$4" >> "$CB_HISTORY_FILE"
}

cb_history_last() { [[ -f "$CB_HISTORY_FILE" ]] && tail -n 1 "$CB_HISTORY_FILE" || true; }

# Relative form for the menu, e.g. "3 days ago, freed 9.1G".
# (format_kb comes from measure.sh, sourced before config.sh in the entrypoints.)
cb_history_last_human() {
  local line ts freed when now days
  line="$(cb_history_last)"; [[ -n "$line" ]] || return 0
  ts="$(printf '%s' "$line" | cut -f1)"; freed="$(printf '%s' "$line" | cut -f3)"
  when="$(date -j -f '%Y-%m-%dT%H:%M:%S' "$ts" +%s 2>/dev/null || echo 0)"
  now="$(date +%s)"
  if [[ "$when" -eq 0 ]]; then printf '%s' "$ts"; return 0; fi
  days=$(( (now - when) / 86400 ))
  printf '%d days ago, freed %s' "$days" "$(format_kb "$freed")"
}
