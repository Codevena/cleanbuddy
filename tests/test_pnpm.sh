#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"
# shellcheck source=lib/measure.sh
source "$DIR/../lib/measure.sh"
# shellcheck source=lib/cleaners/pnpm.sh
source "$DIR/../lib/cleaners/pnpm.sh"

chmod +x "$DIR/stubs/pnpm"
export PATH="$DIR/stubs:$PATH"
export PNPM_STUB_STORE
PNPM_STUB_STORE="$(mktempdir)/store"
mkdir -p "$PNPM_STUB_STORE/keep" "$PNPM_STUB_STORE/orphan"
printf 'x%.0s' {1..8192} > "$PNPM_STUB_STORE/orphan/big"

assert_eq "$(pnpm_store_path)" "$PNPM_STUB_STORE" "store path via pnpm"
assert_contains "$(pnpm_scan)" "$PNPM_STUB_STORE" "scan lists store"
freed="$(pnpm_clean "$PNPM_STUB_STORE")"
assert_success test "$freed" -ge 0
assert_fail test -d "$PNPM_STUB_STORE/orphan"   # prune removed orphan
rm -rf "$(dirname "$PNPM_STUB_STORE")"
cb_test_summary
