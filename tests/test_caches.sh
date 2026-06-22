#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"
# shellcheck source=lib/measure.sh
source "$DIR/../lib/measure.sh"
# shellcheck source=lib/safety.sh
source "$DIR/../lib/safety.sh"

fakehome="$(mktempdir)"
export HOME="$fakehome"
mkdir -p "$HOME/Library/Caches/ms-playwright/x" "$HOME/Library/Caches/trivy/y"
printf 'x%.0s' {1..4096} > "$HOME/Library/Caches/ms-playwright/x/f"
CB_ALLOWED_ROOTS=("$HOME/Library/Caches")
# shellcheck source=lib/cleaners/caches.sh
source "$DIR/../lib/cleaners/caches.sh"

assert_contains "$(caches_paths)" "ms-playwright" "lists playwright cache"
assert_contains "$(caches_scan)" "auto" "scan marks auto"
freed="$(caches_clean "$HOME/Library/Caches/ms-playwright")"
assert_fail test -d "$HOME/Library/Caches/ms-playwright"
assert_success test "$freed" -ge 4
rm -rf "$fakehome"
cb_test_summary
