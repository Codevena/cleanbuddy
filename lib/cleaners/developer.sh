#!/usr/bin/env bash
# Cleaner: .next caches + node_modules under BASE_DIR. SOURCE this file.
# shellcheck disable=SC2034  # public-API globals consumed by the main harness
DEVELOPER_TITLE="Developer (.next + node_modules)"
DEVELOPER_AUTO="yes"

developer_project_inactive() { # dir days -> 0 if inactive
  # Inactive only if ALL activity signals are old: max(last commit, newest
  # working-tree source mtime). This avoids auto-deleting node_modules of a
  # project with uncommitted work or a fresh `git init` (no commits yet).
  local dir="$1" days="$2" cutoff now commit_ct file_mt last
  now="$(date +%s)"
  cutoff=$(( now - days * 86400 ))
  commit_ct=0
  if [[ -e "$dir/.git" || -L "$dir/.git" ]]; then
    commit_ct="$(git -C "$dir" log -1 --format=%ct 2>/dev/null)" || return 1
    [[ "$commit_ct" =~ ^[0-9]+$ ]] || return 1
  fi
  # Fast path: a recent commit alone => ACTIVE; skip the expensive source-file find.
  [[ "$commit_ct" -ge "$cutoff" ]] && return 1
  # Commit old (or no git): check newest working-tree source mtime for uncommitted activity.
  # `|| true`: `head -1` closes the pipe early (SIGPIPE upstream) AND BSD xargs
  # runs `stat` once even with no input — either makes the pipeline non-zero
  # under pipefail, which would abort a `set -e` caller. Tolerate both.
  file_mt="$(find "$dir" \( -name node_modules -o -name .next -o -name .git \) -prune -o -type f -print0 2>/dev/null \
    | xargs -0 stat -f '%m' 2>/dev/null | sort -rn | head -1 || true)"
  [[ "$file_mt" =~ ^[0-9]+$ ]] || file_mt=0
  last=$(( commit_ct > file_mt ? commit_ct : file_mt ))
  [[ "$last" -lt "$cutoff" ]]
}

# project root = the dir containing the .next/node_modules' parent project
_dev_project_of() { # path(.next or node_modules) -> nearest project dir under BASE_DIR
  local relative="${1#"$BASE_DIR"/}"
  if [[ "$relative" == */* ]]; then
    printf '%s/%s\n' "$BASE_DIR" "${relative%%/*}"
  else
    printf '%s\n' "$BASE_DIR"
  fi
}

_dev_modules_inactive() { # project node_modules days
  local project="$1" package="${2%/*}"
  developer_project_inactive "$project" "$3" || return 1
  if [[ "$package" != "$project" && ( -e "$package/.git" || -L "$package/.git" ) ]]; then
    developer_project_inactive "$package" "$3" || return 1
  fi
  return 0
}

# A .next younger than this is treated as being written right now (build or `next dev`).
DEV_NEXT_RECENT_MINUTES=60
# Command lines of processes that build or serve from a .next directory. `bin/next`
# without a leading "/" also matches npm's `node_modules/.bin/next` (plain `next` = dev).
DEV_NEXT_PROCESS_PATTERN='next-server|next-build|next (build|dev|start)|bin/next( |$)'

# Prints the working directory (physical path) of every running next process.
# Always returns 0: pgrep exits 1 when nothing matches and lsof exits 1 for a PID
# that vanished meanwhile; either would abort a `set -e` caller. Each lsof call is
# guarded on its own so one vanished PID does not drop the PIDs after it. `-b -w`
# avoids kernel-blocking stat()/readlink() calls on every mounted filesystem (such
# as stale SMB shares when away from the network) and suppresses the resulting
# warnings. Only PIDs are requested (never command lines: they can carry secrets)
# and stderr is silenced so a missing pgrep/lsof does not fill the watcher's error log.
_dev_running_next_dirs() {
  local pids pid
  pids="$(pgrep -f "$DEV_NEXT_PROCESS_PATTERN" 2>/dev/null || true)"
  for pid in $pids; do
    lsof -b -w -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' || true
  done
  return 0
}

# 0 = the .next must not be deleted: something inside it changed recently, or a
# running next process has its working directory in the project (or below it).
# lsof reports physical paths while find yields logical ones (/private/var vs
# /var), so the project dir is resolved with pwd -P before comparing.
developer_next_in_use() { # next-dir running-cwds(newline-separated) -> 0 if in use
  local dir="$1" running_cwds="$2" proj cwd
  [[ -n "$(find "$dir" -mmin -"$DEV_NEXT_RECENT_MINUTES" -print -quit 2>/dev/null)" ]] && return 0
  proj="$(cd "$(dirname "$dir")" 2>/dev/null && pwd -P)" || return 1
  while IFS= read -r cwd; do
    [[ -n "$cwd" ]] || continue
    # the "/" keeps a process in "<proj>2" from protecting "<proj>"
    [[ "$cwd" == "$proj" || "$cwd" == "$proj"/* ]] && return 0
  done <<< "$running_cwds"
  return 1
}

developer_scan() { # optional $1 = "auto" -> skip work on active node_modules
  local mode="${1:-}" proj kb d running_cwds
  running_cwds="$(_dev_running_next_dirs)"
  # .next is a pure build cache, but deleting one that is being written or served
  # breaks the build/server — skip those (see developer_next_in_use).
  # .next dirs (skip those nested in node_modules). Parallelized du via parallel_du_kb.
  # skip any path with a literal newline or TAB (cannot fit the TAB-line format).
  while IFS=$'\t' read -r kb d; do
    [[ "$d" == *$'\n'* || "$d" == *$'\t'* ]] && continue
    [[ "$kb" -gt 0 ]] || continue
    developer_next_in_use "$d" "$running_cwds" && continue
    printf '%s\t%s\t%s\t%s\n' "$kb" "$d" ".next — ${d#"$BASE_DIR"/}" "auto"
  done < <(find "$BASE_DIR" \( -name .git -o -name node_modules \) -prune -o -type d -name .next -print0 2>/dev/null \
    | parallel_du_kb)

  if [[ "$mode" == auto ]]; then
    # auto mode: classify FIRST, then du only auto-eligible dirs. Active node_modules
    # are `manual` (never in the auto set) so we skip them entirely — no du wasted.
    while IFS= read -r -d '' d; do
      [[ "$d" == *$'\n'* || "$d" == *$'\t'* || "$d" == *..* ]] && continue
      proj="$(_dev_project_of "$d")"
      if [[ "$proj" == "$BASE_DIR" ]]; then
        kb="$(dir_size_kb "$d")"; [[ "$kb" -gt 0 ]] || continue
        printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/} (orphan)" "auto"
      elif _dev_modules_inactive "$proj" "$d" "$INACTIVE_DAYS"; then
        kb="$(dir_size_kb "$d")"; [[ "$kb" -gt 0 ]] || continue
        printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/}" "auto"
      fi
      # active node_modules: skip (manual, not in auto set) — no du, no emit.
    done < <(find "$BASE_DIR" -name .git -prune -o -type d -name node_modules -prune -print0 2>/dev/null)
  else
    # full mode: du is parallelized; activity check is per-item (fast). Emit all.
    while IFS=$'\t' read -r kb d; do
      [[ "$d" == *$'\n'* || "$d" == *$'\t'* ]] && continue
      [[ "$kb" -gt 0 ]] || continue
      proj="$(_dev_project_of "$d")"
      if [[ "$proj" == "$BASE_DIR" ]]; then
        # orphan node_modules directly under BASE_DIR — no project; never run the
        # (expensive, whole-tree) activity check on BASE_DIR. Safe to drop.
        printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/} (orphan)" "auto"
      elif _dev_modules_inactive "$proj" "$d" "$INACTIVE_DAYS"; then
        printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/}" "auto"
      else
        printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/} (active)" "manual"
      fi
    done < <(find "$BASE_DIR" -name .git -prune -o -type d -name node_modules -prune -print0 2>/dev/null \
      | parallel_du_kb)
  fi
  return 0
}
# Note: pruning node_modules means find never descends into one, so nested
# (package-level) node_modules are never listed — only each project's top one.

developer_clean() { # path...
  local total=0 kb p
  for p in "$@"; do
    [[ "$p" == "$BASE_DIR"/* ]] || continue
    case "${p##*/}" in .next|node_modules) ;; *) continue ;; esac
    kb="$(dir_size_kb "$p")"
    # Re-check: a build may have started since the scan (preview, confirmation,
    # the node_modules pass). Freshly computed cwd list, right before deleting.
    if [[ "$(basename "$p")" == .next ]] && developer_next_in_use "$p" "$(_dev_running_next_dirs)"; then
      continue
    fi
    if safe_rm "$p"; then total=$((total + kb)); fi
  done
  echo "$total"
}
