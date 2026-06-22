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
summary_out="$(ui_summary "512M" "10G" "11G")"
assert_contains "$summary_out" "Freed" "ui_summary contains Freed"
assert_contains "$summary_out" "512M" "ui_summary contains freed amount"

# ui_header must contain "free of" and "% used" with new layout
header_out2="$(ui_header 13 25)"
assert_contains "$header_out2" "free of" "header shows free of NNN GB"
assert_contains "$header_out2" "% used" "header shows % used"

# ui_header also shows disk usage gauge line (contains %)
header_out="$(ui_header 13 25)"
assert_contains "$header_out" "%" "header shows disk usage percent"

# ui_gauge 50 10: colors stripped -> 5 filled blocks (▓) + 5 empty blocks (░)
gauge_raw="$(ui_gauge 50 10)"
gauge_plain="$(printf '%s' "$gauge_raw" | sed 's/\x1b\[[0-9;]*m//g')"
assert_contains "$gauge_plain" "▓▓▓▓▓" "ui_gauge 50% has 5 filled blocks"
assert_contains "$gauge_plain" "░░░░░" "ui_gauge 50% has 5 empty blocks"

# ui_gauge with NO_COLOR: output must not contain ANSI escapes
_gauge_nocolor() { export NO_COLOR=1; ui_gauge 50 10; unset NO_COLOR; }
gauge_nocolor="$(_gauge_nocolor)"
CB_TEST_COUNT=$((CB_TEST_COUNT + 1))
if printf '%s' "$gauge_nocolor" | grep -q $'\033\['; then
  printf '  NOT NO_COLOR gauge: ANSI present\n' >&2
  CB_TEST_FAILURES=$((CB_TEST_FAILURES + 1))
else
  printf '  ok  NO_COLOR gauge: no ANSI\n'
fi

cb_test_summary
