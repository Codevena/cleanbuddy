#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"
# shellcheck source=lib/measure.sh
source "$DIR/../lib/measure.sh"
# shellcheck source=lib/report.sh
source "$DIR/../lib/report.sh"


assert_eq "$(bar 10 10 4)" "████" "full bar"
assert_eq "$(bar 0 10 4)" "" "empty bar"
assert_contains "$(bar 1 1000 20)" "█" "min one block"

lines=$'2048\t/a\tProject A\tauto\n1024\t/b\tProject B\tauto\n512\t/c\tProject C\tauto'
assert_eq "$(printf '%s' "$lines" | sum_kb)" "3584" "sum"

out="$(printf '%s' "$lines" | render_candidates "Test" 2)"
assert_contains "$out" "Project A" "shows biggest"
assert_contains "$out" "weitere" "summarizes the rest"
cb_test_summary
