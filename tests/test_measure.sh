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

# parallel_du_kb: two temp dirs -> two "kb<TAB>path" lines with numeric kb
pdu_dir1="$(mktempdir)"; printf 'x%.0s' {1..4096} > "$pdu_dir1/f1"
pdu_dir2="$(mktempdir)"; printf 'x%.0s' {1..4096} > "$pdu_dir2/f2"
pdu_out="$(printf '%s\0%s\0' "$pdu_dir1" "$pdu_dir2" | parallel_du_kb)"
assert_contains "$pdu_out" "$pdu_dir1" "parallel_du_kb lists dir1"
assert_contains "$pdu_out" "$pdu_dir2" "parallel_du_kb lists dir2"
# each line must start with a numeric kb field
pdu_line1="$(printf '%s\n' "$pdu_out" | grep "$pdu_dir1")"
pdu_kb1="$(printf '%s' "$pdu_line1" | cut -f1)"
assert_success test "$pdu_kb1" -ge 1
pdu_line2="$(printf '%s\n' "$pdu_out" | grep "$pdu_dir2")"
pdu_kb2="$(printf '%s' "$pdu_line2" | cut -f1)"
assert_success test "$pdu_kb2" -ge 1
# empty stdin -> no output, exit 0
pdu_empty="$(printf '' | parallel_du_kb)"
assert_eq "$pdu_empty" "" "parallel_du_kb empty stdin -> no output"
assert_success /opt/homebrew/bin/bash -c 'source "'"$DIR/../lib/measure.sh"'" && printf "" | parallel_du_kb' "parallel_du_kb empty stdin exit 0"
rm -rf "$pdu_dir1" "$pdu_dir2"

# disk_used_pct: must return an integer 0-100 for /
dup_val="$(disk_used_pct /)"
assert_success test "$dup_val" -ge 0
assert_success test "$dup_val" -le 100

# disk_total_gb: must return a positive integer for /
dtg_val="$(disk_total_gb /)"
assert_success test "$dtg_val" -gt 0
assert_success test "$dtg_val" -le 2000

cb_test_summary
