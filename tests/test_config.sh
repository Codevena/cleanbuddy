#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"

XDG_CONFIG_HOME="$(mktempdir)"
export XDG_CONFIG_HOME
# shellcheck source=lib/measure.sh
source "$DIR/../lib/measure.sh"   # format_kb, used by cb_history_last_human
# shellcheck source=config.sh
source "$DIR/../config.sh"
cb_load_config

assert_eq "$THRESHOLD_GB" "25" "default threshold"
assert_eq "$INACTIVE_DAYS" "30" "default inactive"
assert_success test -d "$CB_CONFIG_DIR"

# user override
printf 'THRESHOLD_GB=10\n' > "$CB_CONFIG_FILE"
chmod 600 "$CB_CONFIG_FILE"   # deterministic regardless of caller umask (else load may refuse it)
cb_load_config
assert_eq "$THRESHOLD_GB" "10" "override threshold"

cb_history_append "auto" 1000 2000 3000
assert_contains "$(cb_history_last)" "auto" "history records mode"
assert_contains "$(cb_history_last)" "1000" "history records freed kb"
assert_contains "$(cb_history_last_human)" "frei gemacht" "relative history form"

# cb_save_config + cb_load_config round-trip
THRESHOLD_GB=42
cb_save_config
cb_load_config
assert_eq "$THRESHOLD_GB" "42" "save/load round-trip THRESHOLD_GB=42"
# Config file must be mode 600
cfg_mode="$(stat -f '%Lp' "$CB_CONFIG_FILE" 2>/dev/null)"
assert_eq "$cfg_mode" "600" "config file mode is 600"

rm -rf "$XDG_CONFIG_HOME"
cb_test_summary
