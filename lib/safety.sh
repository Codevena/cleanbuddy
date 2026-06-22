#!/usr/bin/env bash
# Guarded deletion + locking. SOURCE this file.
CB_ALLOWED_ROOTS=("${CB_ALLOWED_ROOTS[@]:-}")

_cb_under_root() { # path root -> 0 if path is strictly under root
  local path="$1" root="$2"
  [[ -n "$root" ]] || return 1
  [[ "$path" == "$root"/* ]] || return 1
  return 0
}

safe_rm() { # path
  local p="$1" r root ok=1 realp realroot
  [[ -n "$p" ]]            || { echo "safe_rm: empty path refused" >&2; return 1; }
  [[ "$p" == /* ]]        || { echo "safe_rm: non-absolute path refused: $p" >&2; return 1; }
  [[ "$p" != *".."* ]]    || { echo "safe_rm: path contains '..' refused: $p" >&2; return 1; }
  # normalize: strip trailing slashes so "/root/" cannot bypass the equality check
  while [[ "$p" == */ && "$p" != "/" ]]; do p="${p%/}"; done
  [[ ! -L "$p" ]]         || { echo "safe_rm: refusing to delete a symlink: $p" >&2; return 1; }
  [[ -d "$p" ]]           || { echo "safe_rm: not a directory: $p" >&2; return 1; }
  # Resolve symlinks across the WHOLE path (parents included) via `cd … && pwd -P`
  # and re-check against the resolved roots, so a symlinked parent cannot escape
  # the allowlist. (macOS has no reliable `realpath`; pwd -P resolves links.)
  realp="$(cd "$p" 2>/dev/null && pwd -P)" || { echo "safe_rm: cannot resolve: $p" >&2; return 1; }
  for r in "${CB_ALLOWED_ROOTS[@]}"; do
    root="$r"; while [[ "$root" == */ && "$root" != "/" ]]; do root="${root%/}"; done
    realroot="$(cd "$root" 2>/dev/null && pwd -P)" || continue
    [[ "$realp" == "$realroot" ]] && { echo "safe_rm: refusing to delete a root: $realp" >&2; return 1; }
    if _cb_under_root "$realp" "$realroot"; then ok=0; break; fi
  done
  [[ "$ok" -eq 0 ]] || { echo "safe_rm: path outside allowed roots: $p" >&2; return 1; }
  rm -rf "$realp"
}

# Lock via mkdir + pidfile. Releases immediately after the command (no trap
# reliance). Recovery: a DEAD-PID lock is stolen at once; an EMPTY pidfile is
# only treated as stale once the lock is older than STALE_SECS — so two racing
# acquirers can't both see "empty -> stale" and both proceed (TOCTOU-safe),
# while a real crash (which leaves an empty lock) still self-heals after an hour.
# Returns 75 when the lock cannot be acquired; otherwise the command's exit code.
with_lock() { # lockfile cmd...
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
