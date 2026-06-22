#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"
# shellcheck source=lib/measure.sh
source "$DIR/../lib/measure.sh"

assert_eq "$(format_kb 1048576)" "1.0G" "1G"
assert_eq "$(format_kb 524288)" "512M" "512M"
assert_eq "$(format_kb 200)" "200K" "200K"

tmp="$(mktempdir)"; mkdir -p "$tmp/sub"; printf 'x%.0s' {1..4096} > "$tmp/sub/f"
kb="$(dir_size_kb "$tmp")"
assert_success test "$kb" -ge 4
assert_eq "$(dir_size_kb "$tmp/does-not-exist")" "0" "missing dir is 0"
assert_success test "$(free_space_gb /)" -ge 0
rm -rf "$tmp"
cb_test_summary
