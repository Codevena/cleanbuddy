#!/usr/bin/env bash
set -euo pipefail
(( ${BASH_VERSINFO[0]:-0} >= 4 )) || { echo "Cleanbuddy braucht bash >= 4 (brew install bash)"; exit 1; }
# Resolve symlinks so the installed ~/.local/bin/cleanbuddy symlink still locates lib/.
_SRC="${BASH_SOURCE[0]}"
while [[ -L "$_SRC" ]]; do
  _D="$(cd -P "$(dirname "$_SRC")" && pwd)"; _SRC="$(readlink "$_SRC")"
  [[ "$_SRC" != /* ]] && _SRC="$_D/$_SRC"
done
ROOT="$(cd -P "$(dirname "$_SRC")" && pwd)"
# shellcheck source=lib/measure.sh
source "$ROOT/lib/measure.sh"
# shellcheck source=lib/safety.sh
source "$ROOT/lib/safety.sh"
# shellcheck source=lib/report.sh
source "$ROOT/lib/report.sh"
# shellcheck source=lib/ui.sh
source "$ROOT/lib/ui.sh"
# shellcheck source=config.sh
source "$ROOT/config.sh"
# shellcheck source=lib/cleaners/developer.sh
source "$ROOT/lib/cleaners/developer.sh"
# shellcheck source=lib/cleaners/pnpm.sh
source "$ROOT/lib/cleaners/pnpm.sh"
# shellcheck source=lib/cleaners/caches.sh
source "$ROOT/lib/cleaners/caches.sh"
# shellcheck source=lib/cleaners/docker.sh
source "$ROOT/lib/cleaners/docker.sh"
# shellcheck source=lib/core.sh
source "$ROOT/lib/core.sh"
# shellcheck source=lib/watch.sh
source "$ROOT/lib/watch.sh"
cb_load_config; cb_build_registry
# Treat a busy lock (75) as a clean skip; propagate any REAL failure so it lands
# in the launchd StandardErrorPath log instead of being silently swallowed.
rc=0; with_lock "$CB_LOCK_FILE" cb_watch_run || rc=$?
[[ "$rc" -eq 75 ]] && exit 0
exit "$rc"
