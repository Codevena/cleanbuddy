#!/usr/bin/env bash
# Cleaner: pnpm store prune. SOURCE this file.
# shellcheck disable=SC2034  # public-API globals consumed by the main harness
PNPM_TITLE="pnpm store (orphaned packages)"
PNPM_AUTO="yes"

pnpm_store_path() {
  if command -v pnpm >/dev/null 2>&1; then
    pnpm store path 2>/dev/null || echo "$HOME/Library/pnpm/store"
  else
    echo "$HOME/Library/pnpm/store"
  fi
}

pnpm_scan() {
  command -v pnpm >/dev/null 2>&1 || return 0
  local store kb; store="$(pnpm_store_path)"
  [[ -d "$store" ]] || return 0
  kb="$(dir_size_kb "$store")"
  printf '%s\t%s\t%s\t%s\n' "$kb" "$store" "pnpm store prune" "auto"
}

pnpm_clean() { # path... (path is the store; prune is global)
  command -v pnpm >/dev/null 2>&1 || { echo 0; return 0; }
  local store before after; store="$(pnpm_store_path)"
  before="$(dir_size_kb "$store")"
  pnpm store prune >/dev/null 2>&1 || true
  after="$(dir_size_kb "$store")"
  echo $(( before > after ? before - after : 0 ))
}
