#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"
# shellcheck source=lib/measure.sh
source "$DIR/../lib/measure.sh"
# shellcheck source=lib/safety.sh
source "$DIR/../lib/safety.sh"
# shellcheck source=lib/cleaners/developer.sh
source "$DIR/../lib/cleaners/developer.sh"

BASE_DIR="$(mktempdir)"
INACTIVE_DAYS=30
CB_ALLOWED_ROOTS=("$BASE_DIR")

# active project: a fresh git repo
mkdir -p "$BASE_DIR/active/node_modules/x" "$BASE_DIR/active/.next"
( cd "$BASE_DIR/active" && git init -q && git config user.email t@t && git config user.name t \
    && echo hi > a.txt && git add a.txt && git commit -qm init )
echo data > "$BASE_DIR/active/node_modules/x/f"
echo cache > "$BASE_DIR/active/.next/c"

# inactive project: git repo with an old commit
mkdir -p "$BASE_DIR/old/node_modules/y"
( cd "$BASE_DIR/old" && git init -q && git config user.email t@t && git config user.name t \
    && echo hi > a.txt && git add a.txt \
    && GIT_AUTHOR_DATE="2020-01-01T00:00:00" GIT_COMMITTER_DATE="2020-01-01T00:00:00" git commit -qm init )
echo data > "$BASE_DIR/old/node_modules/y/f"
# make the old project's source file genuinely old too (so BOTH signals are old)
touch -t 202001010000 "$BASE_DIR/old/a.txt"

# old-commit-but-recently-touched: old commit, but a freshly modified source
# file -> uncommitted activity -> must count as ACTIVE (not inactive)
mkdir -p "$BASE_DIR/touched/node_modules/z"
( cd "$BASE_DIR/touched" && git init -q && git config user.email t@t && git config user.name t \
    && echo hi > a.txt && git add a.txt \
    && GIT_AUTHOR_DATE="2020-01-01T00:00:00" GIT_COMMITTER_DATE="2020-01-01T00:00:00" git commit -qm init )
echo "work in progress" > "$BASE_DIR/touched/a.txt"   # mtime = now

assert_fail developer_project_inactive "$BASE_DIR/active" 30   # active -> not inactive
assert_success developer_project_inactive "$BASE_DIR/old" 30   # all signals old -> inactive
assert_fail developer_project_inactive "$BASE_DIR/touched" 30  # old commit but fresh file -> active

scan="$(developer_scan)"
assert_contains "$scan" "$BASE_DIR/active/.next" ".next listed"
assert_contains "$scan" "(aktiv)" "active node_modules tagged"
# inactive node_modules carries the auto flag; active one is manual:
assert_contains "$(printf '%s\n' "$scan" | grep "$BASE_DIR/old/node_modules")" "auto" "inactive nm is auto"
assert_contains "$(printf '%s\n' "$scan" | grep "$BASE_DIR/active/node_modules")" "manual" "active nm is manual"

# clean only the .next, verify it's gone and node_modules survives
developer_clean "$BASE_DIR/active/.next" >/dev/null
assert_fail test -d "$BASE_DIR/active/.next"
assert_success test -d "$BASE_DIR/active/node_modules"

rm -rf "$BASE_DIR"
cb_test_summary
