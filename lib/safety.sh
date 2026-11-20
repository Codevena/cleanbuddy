#!/usr/bin/env bash
# Guarded deletion + locking. SOURCE this file.
CB_ALLOWED_ROOTS=("${CB_ALLOWED_ROOTS[@]:-}")

safe_rm() {
  python3 -I "${BASH_SOURCE[0]%/*}/remove_directory.py" "$1" "${CB_ALLOWED_ROOTS[@]}"
}

# Lock via mkdir + pidfile. Releases immediately after the command (no trap
# reliance). Recovery: a DEAD-PID lock is stolen at once; an EMPTY pidfile is
# only treated as stale once the lock is older than STALE_SECS — so two racing
# acquirers can't both see "empty -> stale" and both proceed (TOCTOU-safe),
# while a real crash (which leaves an empty lock) still self-heals after an hour.
# Returns 75 when the lock cannot be acquired; otherwise the command's exit code.
with_lock() (
  local lock="$1"
  # flock belongs to the shared open-file description. Keep it in this shell
  # across legacy recovery and cleanup, including early returns and signals.
  exec 9>>"$lock.guard" || return 75
  python3 -I -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)' 2>/dev/null || return 75
  _with_legacy_lock "$@" 9>&-
)

_with_legacy_lock() { # lockfile cmd...
  local lock="$1"; shift
  local STALE_SECS=3600
  if ! mkdir "$lock" 2>/dev/null; then
    local opid now mtime age
    opid="$(cat "$lock/pid" 2>/dev/null || echo "")"
    if [[ -n "$opid" ]] && kill -0 "$opid" 2>/dev/null; then
      echo "with_lock: already locked: $lock" >&2; return 75            # live owner
    elif [[ -z "$opid" ]]; then
      now="$(date +%s)"; mtime="$(stat -f '%m' "$lock" 2>/dev/null || echo "$now")"
      age=$(( now - mtime ))
      if (( age < STALE_SECS )); then
        echo "with_lock: already locked: $lock" >&2; return 75          # young + empty: acquiring
      fi
    fi
    # dead PID, or old + empty -> stale: steal it
    rm -rf "$lock"
    mkdir "$lock" 2>/dev/null || { echo "with_lock: already locked: $lock" >&2; return 75; }
  fi
  echo "$$" > "$lock/pid"
  local rc=0
  "$@" || rc=$?
  rm -rf "$lock"
  return "$rc"
}
