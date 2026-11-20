#!/usr/bin/env bash
# Cleaner: regenerable system caches. SOURCE this file.
# shellcheck disable=SC2034  # public-API globals consumed by the main harness
CACHES_TITLE="System caches (playwright, trivy, Xcode DerivedData)"
CACHES_AUTO="yes"

caches_paths() {
  local p
  for p in \
    "$HOME/Library/Caches/ms-playwright" \
    "$HOME/Library/Caches/trivy" \
    "$HOME/Library/Developer/Xcode/DerivedData"; do
    [[ "$p" == *$'\n'* || "$p" == *$'\t'* || "$p" == *..* ]] && continue
    [[ -d "$p" ]] && printf '%s\n' "$p"
  done
  return 0
}

caches_scan() {
  local p kb
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    [[ "$p" == *$'\n'* || "$p" == *$'\t'* ]] && continue   # candidate format is TAB-delimited
    kb="$(dir_size_kb "$p")"; [[ "$kb" -gt 0 ]] || continue
    printf '%s\t%s\t%s\t%s\n' "$kb" "$p" "Cache — ${p#"$HOME"/}" "auto"
  done < <(caches_paths)
}

caches_clean() { # path...
  local total=0 kb p
  for p in "$@"; do
    case "$p" in
      "$HOME/Library/Caches/ms-playwright"|"$HOME/Library/Caches/trivy"|"$HOME/Library/Developer/Xcode/DerivedData") ;;
      *) continue ;;
    esac
    kb="$(dir_size_kb "$p")"
    if safe_rm "$p"; then total=$((total + kb)); fi
  done
  echo "$total"
}
