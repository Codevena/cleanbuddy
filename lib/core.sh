#!/usr/bin/env bash
# Cleaner registry + orchestration logic (no TUI). SOURCE this file.

cb_build_registry() {
  CB_CLEANERS=()
  [[ "${ENABLE_DEVELOPER:-true}" == true ]] && CB_CLEANERS+=(developer)
  [[ "${ENABLE_PNPM:-true}"      == true ]] && CB_CLEANERS+=(pnpm)
  [[ "${ENABLE_CACHES:-true}"    == true ]] && CB_CLEANERS+=(caches)
  [[ "${ENABLE_DOCKER:-true}"    == true ]] && CB_CLEANERS+=(docker)
  return 0   # last `&&` must not leak a non-zero status to a `set -e` caller
}

cb_scan_all() { # -> name \t kb \t path \t label \t flags
  local name line
  for name in "${CB_CLEANERS[@]}"; do
    while IFS= read -r line; do
      [[ -n "$line" ]] && printf '%s\t%s\n' "$name" "$line"
    done < <("${name}_scan")
  done
  return 0   # the loop body's trailing `&&` must not leak non-zero to pipefail callers
}

cb_auto_candidates() { # -> name \t path   (AUTO=yes cleaners, auto-flagged lines)
  local name path flags auto_var auto_val
  while IFS=$'\t' read -r name _kb path _label flags; do
    auto_var="$(tr '[:lower:]' '[:upper:]' <<< "$name")_AUTO"
    auto_val=no
    [[ -v "$auto_var" ]] && auto_val="${!auto_var}"   # set-u-safe: only indirect-expand if set
    [[ "$auto_val" == yes ]] || continue
    [[ ",$flags," == *",auto,"* ]] || continue
    printf '%s\t%s\n' "$name" "$path"
  done < <(cb_scan_all)
}

cb_auto_scan() { # -> name<TAB>kb<TAB>path<TAB>label<TAB>flags  (only AUTO=yes cleaners; never hits the Docker daemon)
  local name auto_var auto_val line
  for name in "${CB_CLEANERS[@]}"; do
    auto_var="$(tr '[:lower:]' '[:upper:]' <<< "$name")_AUTO"
    auto_val=no
    [[ -v "$auto_var" ]] && auto_val="${!auto_var}"
    [[ "$auto_val" == yes ]] || continue
    while IFS= read -r line; do
      [[ -n "$line" ]] && printf '%s\t%s\n' "$name" "$line"
    done < <("${name}_scan" auto)   # auto mode: cleaners may skip work on never-auto items
  done
  return 0
}

cb_run() { # name path... -> freed KB
  local name="$1"; shift
  "${name}_clean" "$@"
}

cb_run_auto() { # -> total freed KB
  # No associative arrays (must run under bash 3.2 via launchd). Iterate cleaners
  # in registry order; for each AUTO=yes cleaner, collect its auto-flagged paths.
  local total=0 name auto_var auto_val title_var title path flags
  for name in "${CB_CLEANERS[@]}"; do
    auto_var="$(tr '[:lower:]' '[:upper:]' <<< "$name")_AUTO"
    auto_val=no
    [[ -v "$auto_var" ]] && auto_val="${!auto_var}"   # set-u-safe
    [[ "$auto_val" == yes ]] || continue
    local -a paths=()
    while IFS=$'\t' read -r _kb path _label flags; do
      [[ ",$flags," == *",auto,"* ]] || continue
      paths+=("$path")
    done < <("${name}_scan")
    if [[ ${#paths[@]} -gt 0 ]]; then
      title_var="$(tr '[:lower:]' '[:upper:]' <<< "$name")_TITLE"
      title="$name"; [[ -v "$title_var" ]] && title="${!title_var}"
      printf '· %s …\n' "$title" >&2   # per-category progress (stderr; watcher logs it)
      total=$(( total + $(cb_run "$name" "${paths[@]}") ))
    fi
  done
  echo "$total"
}
