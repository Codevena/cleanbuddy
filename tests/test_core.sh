#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"

# Build an isolated env with two fake cleaners to exercise the registry generically.
export XDG_CONFIG_HOME
XDG_CONFIG_HOME="$(mktempdir)"
ROOT="$(cd "$DIR/.." && pwd)"
# shellcheck source=lib/measure.sh
source "$ROOT/lib/measure.sh"
# shellcheck source=lib/safety.sh
source "$ROOT/lib/safety.sh"
# shellcheck source=config.sh
source "$ROOT/config.sh"; cb_load_config

# stub cleaners — *_AUTO vars are read via indirect expansion in lib/core.sh
# shellcheck disable=SC2034
ALPHA_AUTO="yes"; alpha_scan() { printf '10\t/a\tAlpha\tauto\n20\t/am\tAlphaManual\tmanual\n'; }
alpha_clean() { echo $(( $# * 5 )); }
# shellcheck disable=SC2034
BETA_AUTO="no";  beta_scan()  { printf '99\t/b\tBeta\tguarded,manual\n'; }
beta_clean()  { echo 0; }

# shellcheck source=lib/core.sh
source "$ROOT/lib/core.sh"
CB_CLEANERS=(alpha beta)

scan="$(cb_scan_all)"
assert_contains "$scan" "alpha"$'\t'"10" "scan prefixes cleaner name"
auto="$(cb_auto_candidates)"
assert_contains "$auto" "alpha"$'\t'"/a" "auto keeps alpha auto line"
assert_fail grep -q "/am" <<< "$auto"           # manual excluded
assert_fail grep -q "beta" <<< "$auto"          # AUTO=no excluded
assert_eq "$(cb_run alpha /a /x)" "10" "dispatch to alpha_clean"
rm -rf "$XDG_CONFIG_HOME"
cb_test_summary
