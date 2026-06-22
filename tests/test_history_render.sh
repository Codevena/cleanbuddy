#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"
ROOT="$(cd "$DIR/.." && pwd)"

# Hermetic: isolated XDG_CONFIG_HOME so we never touch the real ~/.config/cleanbuddy.
HIST_XDG="$(mktempdir)"
HIST_DIR="$HIST_XDG/cleanbuddy"
mkdir -p "$HIST_DIR"
# Fixture: one auto + one manual line (TSV: ts \t mode \t freed_kb \t before_kb \t after_kb).
# Old timestamp so the relative-time path renders "vor N Tagen".
printf '2020-01-01T10:00:00\tauto\t1048576\t10485760\t11534336\n'   >  "$HIST_DIR/history.log"
printf '2020-01-02T12:30:00\tmanual\t524288\t11534336\t12058624\n'  >> "$HIST_DIR/history.log"

# Run the REAL entrypoint under its own `set -euo pipefail`. This is what catches
# the `tac` (macOS-missing -> exit 127) regression end-to-end, not just the helper.
hist_out="$(XDG_CONFIG_HOME="$HIST_XDG" /opt/homebrew/bin/bash "$ROOT/cleanbuddy.sh" --_history 2>/dev/null)"
hist_rc=$?
assert_eq "$hist_rc" "0" "cmd_history runs without error (no tac/127 crash)"
assert_contains "$hist_out" "🤖" "history shows auto icon"
assert_contains "$hist_out" "🧹" "history shows manual icon"
assert_contains "$hist_out" "1.0G" "history shows formatted freed size (auto)"
assert_contains "$hist_out" "512M" "history shows formatted freed size (manual)"
# Newest-first: the manual (2020-01-02) line must appear before the auto (2020-01-01) line.
manual_pos="$(printf '%s\n' "$hist_out" | grep -n '🧹' | head -1 | cut -d: -f1)"
auto_pos="$(printf '%s\n' "$hist_out" | grep -n '🤖' | head -1 | cut -d: -f1)"
assert_success test "$manual_pos" -lt "$auto_pos"

# Empty-history message is preserved.
EMPTY_XDG="$(mktempdir)"; mkdir -p "$EMPTY_XDG/cleanbuddy"
empty_out="$(XDG_CONFIG_HOME="$EMPTY_XDG" /opt/homebrew/bin/bash "$ROOT/cleanbuddy.sh" --_history 2>/dev/null)"
assert_contains "$empty_out" "Noch kein Verlauf" "empty history message preserved"

rm -rf "$HIST_XDG" "$EMPTY_XDG"
cb_test_summary
