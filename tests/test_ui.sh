#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"
# shellcheck source=lib/measure.sh
source "$DIR/../lib/measure.sh"
# shellcheck source=lib/ui.sh
source "$DIR/../lib/ui.sh"

assert_contains "$(ui_header 13 25)" "13" "header shows free gb"
out="$(CB_NOTIFY_DRYRUN=1 ui_notify "Cleanbuddy" "9 GB frei")"
assert_contains "$out" "display notification" "notify builds osascript"
assert_contains "$out" "9 GB frei" "notify carries message"
cb_test_summary
