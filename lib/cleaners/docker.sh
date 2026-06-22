#!/usr/bin/env bash
# Cleaner: Docker prune (manual + guarded only). SOURCE this file.
export LC_NUMERIC=C   # docker_clean uses bc on decimal sizes (e.g. 1.5GB)
DOCKER_TITLE="Docker (system prune, ohne Volumes)"
export DOCKER_AUTO="no"

run_with_timeout() { # secs cmd...   (no gtimeout on this machine)
  # Returns the command's real exit code; returns 124 ONLY on timeout.
  # A flag file (touched by the killer BEFORE it sends SIGTERM) makes the
  # timeout/no-timeout decision race-free: it fixes the primary race where the
  # killer subshell exits before our `wait $pid` returns 143. The only residual
  # ambiguity is a sub-millisecond inverse race when a command finishes at the
  # exact timeout instant — inherent timeout-boundary ambiguity, immaterial for
  # the sole caller `docker_daemon_ready` (which only needs zero/non-zero).
  local secs="$1"; shift
  local _rwt_flag; _rwt_flag="$(mktemp 2>/dev/null || true)"
  [[ -n "$_rwt_flag" ]] && rm -f "$_rwt_flag"   # flag exists only when killer fires
  "$@" & local pid=$!
  ( sleep "$secs"; [[ -n "$_rwt_flag" ]] && touch "$_rwt_flag"; kill -TERM "$pid" 2>/dev/null ) & local killer=$!
  local rc=0
  wait "$pid" 2>/dev/null || rc=$?
  # Decide timeout BEFORE cleanup. With a flag: present => killer fired => timeout.
  # Without a flag (mktemp failed): fall back to rc==143 — our killer is the only
  # thing that SIGTERMs the child, so 143 means the timeout elapsed.
  local timed_out=0
  if [[ -n "$_rwt_flag" ]]; then
    [[ -f "$_rwt_flag" ]] && timed_out=1
    rm -f "$_rwt_flag"
  else
    [[ "$rc" -eq 143 ]] && timed_out=1
  fi
  # Cleanup runs once on both paths. Every kill/wait on the killer is
  # `|| true`-guarded — a terminated `wait` returns 143 which would otherwise
  # abort callers running under `set -e`.
  pkill -P "$killer" 2>/dev/null || true     # kill the child `sleep` FIRST (else it orphans to PID 1)
  kill -TERM "$killer" 2>/dev/null || true   # then the subshell itself
  wait "$killer" 2>/dev/null || true
  [[ "$timed_out" -eq 1 ]] && return 124
  return "$rc"
}

docker_daemon_ready() {
  command -v docker >/dev/null 2>&1 || return 1
  run_with_timeout 5 docker info >/dev/null 2>&1
}

docker_reclaimable_kb() {
  docker_daemon_ready || { echo 0; return 0; }
  # Sum 'Reclaimable' values from JSON. Robust: rows without a parseable size
  # (e.g. "0B", "-", null) are skipped via `capture(...)?` rather than aborting.
  docker system df --format json 2>/dev/null | jq -rs '
    [ .[] | (.Reclaimable // "" | capture("(?<n>[0-9.]+)(?<u>[GMKkTt]?)B")?)
      | select(. != null)
      | (.n|tonumber) * (if (.u=="T" or .u=="t") then 1073741824 elif .u=="G" then 1048576 elif .u=="M" then 1024 elif (.u=="K" or .u=="k") then 1 else 0.001 end)
    ] | (add // 0) | floor' 2>/dev/null || echo 0
}

docker_scan() {
  docker_daemon_ready || return 0
  local kb; kb="$(docker_reclaimable_kb)"; [[ -n "$kb" ]] || kb=0
  printf '%s\t%s\t%s\t%s\n' "$kb" "docker://system" "$DOCKER_TITLE" "guarded,manual"
}

docker_clean() { # args... — must never include --volumes
  local a
  for a in "$@"; do [[ "$a" == "--volumes" ]] && { echo "docker_clean: --volumes is forbidden" >&2; return 1; }; done
  docker_daemon_ready || { echo 0; return 0; }
  local out line num unit
  out="$(docker system prune -af 2>/dev/null || true)"
  # Parse "Total reclaimed space: 1.5GB" — keep BOTH number and unit, -> KB.
  # Docker emits lowercase "kB" for kilobytes, so the unit class includes k/K.
  line="$(printf '%s\n' "$out" | sed -n 's/.*Total reclaimed space: *\([0-9.]*[KMGTkmgt]*B\).*/\1/p' | head -1)"
  [[ -n "$line" ]] || { echo 0; return 0; }
  num="$(printf '%s' "$line" | sed -n 's/^\([0-9.]*\).*/\1/p')"
  unit="$(printf '%s' "$line" | sed -n 's/^[0-9.]*\([KMGTkmgt]*\)B$/\1/p' | tr '[:lower:]' '[:upper:]')"
  local factor
  case "$unit" in
    G) factor=1048576 ;; M) factor=1024 ;; K) factor=1 ;; T) factor=1073741824 ;; *) factor=0 ;;  # plain B -> ~0 KB
  esac
  echo "scale=0; ($num*$factor)/1" | bc
}
