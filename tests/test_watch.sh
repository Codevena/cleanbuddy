#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"
ROOT="$(cd "$DIR/.." && pwd)"
XDG_CONFIG_HOME="$(mktempdir)"
export XDG_CONFIG_HOME
# shellcheck source=lib/measure.sh
source "$ROOT/lib/measure.sh"
# shellcheck source=lib/safety.sh
source "$ROOT/lib/safety.sh"
# shellcheck source=lib/ui.sh
source "$ROOT/lib/ui.sh"
# shellcheck source=config.sh
source "$ROOT/config.sh"; cb_load_config
# shellcheck source=lib/watch.sh
source "$ROOT/lib/watch.sh"

assert_success cb_watch_should_run 10 25     # below threshold -> run
assert_fail    cb_watch_should_run 40 25     # above -> skip

# stub the heavy bits so we can drive cb_watch_run deterministically
free_space_gb() { echo 10; }
free_space_kb() { echo 1000; }
cb_run_auto()   { echo 500; }
export CB_NOTIFY_DRYRUN=1
out="$(cb_watch_run)"
assert_contains "$out" "display notification" "watch notifies on run"
assert_contains "$(cb_history_last)" "auto" "watch logs auto run"
rm -rf "$XDG_CONFIG_HOME"
cb_test_summary
