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
  if [[ -d "$dir/.git" ]]; then
    commit_ct="$(git -C "$dir" log -1 --format=%ct 2>/dev/null || echo 0)"
    [[ "$commit_ct" =~ ^[0-9]+$ ]] || commit_ct=0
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
  dirname "$1"
}

developer_scan() { # optional $1 = "auto" -> skip work on active node_modules
  local mode="${1:-}" proj kb d
  # .next is always safe (pure build cache) — no activity check needed
  # .next dirs (skip those nested in node_modules). Parallelized du via parallel_du_kb.
  # skip any path with a literal newline or TAB (cannot fit the TAB-line format).
  while IFS=$'\t' read -r kb d; do
    [[ "$d" == *$'\n'* || "$d" == *$'\t'* ]] && continue
    [[ "$kb" -gt 0 ]] || continue
    printf '%s\t%s\t%s\t%s\n' "$kb" "$d" ".next — ${d#"$BASE_DIR"/}" "auto"
  done < <(find "$BASE_DIR" \( -name .git -o -name node_modules \) -prune -o -type d -name .next -print0 2>/dev/null \
    | parallel_du_kb)

  if [[ "$mode" == auto ]]; then
    # auto mode: classify FIRST, then du only auto-eligible dirs. Active node_modules
    # are `manual` (never in the auto set) so we skip them entirely — no du wasted.
    while IFS= read -r -d '' d; do
      [[ "$d" == *$'\n'* || "$d" == *$'\t'* ]] && continue
      proj="$(_dev_project_of "$d")"
      if [[ "$proj" == "$BASE_DIR" ]]; then
        kb="$(dir_size_kb "$d")"; [[ "$kb" -gt 0 ]] || continue
        printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/} (verwaist)" "auto"
      elif developer_project_inactive "$proj" "$INACTIVE_DAYS"; then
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
        printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/} (verwaist)" "auto"
      elif developer_project_inactive "$proj" "$INACTIVE_DAYS"; then
        printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/}" "auto"
      else
        printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/} (aktiv)" "manual"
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
    kb="$(dir_size_kb "$p")"
    if safe_rm "$p"; then total=$((total + kb)); fi
  done
  echo "$total"
}
