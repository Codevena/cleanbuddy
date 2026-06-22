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

# fresh `git init` with NO commits: only working-tree files exist. No commit
# signal at all -> must count as ACTIVE so its node_modules stays manual.
mkdir -p "$BASE_DIR/freshgit/node_modules/w"
echo data > "$BASE_DIR/freshgit/node_modules/w/f"
( cd "$BASE_DIR/freshgit" && git init -q && git config user.email t@t && git config user.name t \
    && echo hi > src.txt )   # NO commit

assert_fail developer_project_inactive "$BASE_DIR/active" 30   # active -> not inactive
assert_success developer_project_inactive "$BASE_DIR/old" 30   # all signals old -> inactive
assert_fail developer_project_inactive "$BASE_DIR/touched" 30  # old commit but fresh file -> active
assert_fail developer_project_inactive "$BASE_DIR/freshgit" 30 # no commits + fresh files -> active

scan="$(developer_scan)"
assert_contains "$scan" "$BASE_DIR/active/.next" ".next listed"
assert_contains "$scan" "(active)" "active node_modules tagged"
# inactive node_modules carries the auto flag; active one is manual:
assert_contains "$(printf '%s\n' "$scan" | grep "$BASE_DIR/old/node_modules")" "auto" "inactive nm is auto"

# active node_modules line: must be exactly manual and must NOT carry `auto`
# (deleting an active project's node_modules without consent is the key risk).
active_nm_line="$(printf '%s\n' "$scan" | grep "$BASE_DIR/active/node_modules")"
assert_contains "$active_nm_line" "manual" "active nm is manual"
assert_fail grep -q "auto" <<< "$active_nm_line"   # never auto for an active project

# fresh-git-init (no commits) node_modules line: same safety guarantee.
freshgit_nm_line="$(printf '%s\n' "$scan" | grep "$BASE_DIR/freshgit/node_modules")"
assert_contains "$freshgit_nm_line" "manual" "freshgit nm is manual"
assert_fail grep -q "auto" <<< "$freshgit_nm_line"   # never auto for a fresh-init project

# `developer_scan auto` must SKIP the active project's node_modules entirely
# (active -> manual -> never in the auto set -> no du, not emitted at all),
# while still listing inactive/orphan auto candidates.
scan_auto="$(developer_scan auto)"
assert_fail grep -q "$BASE_DIR/active/node_modules" <<< "$scan_auto"   # active nm skipped in auto mode
assert_fail grep -q "$BASE_DIR/freshgit/node_modules" <<< "$scan_auto" # fresh-init nm skipped in auto mode
assert_fail grep -q "$BASE_DIR/touched/node_modules" <<< "$scan_auto"   # uncommitted-work project (old commit + fresh file) skipped in auto mode
assert_contains "$scan_auto" "$BASE_DIR/old/node_modules" "inactive nm still listed in auto mode"
assert_contains "$scan_auto" "$BASE_DIR/active/.next" ".next still listed in auto mode"
# full mode (no arg) still emits the active nm as manual (active):
assert_contains "$active_nm_line" "(active)" "full mode emits active nm with (active) tag"

# clean only the .next, verify it's gone and node_modules survives
developer_clean "$BASE_DIR/active/.next" >/dev/null
assert_fail test -d "$BASE_DIR/active/.next"
assert_success test -d "$BASE_DIR/active/node_modules"

rm -rf "$BASE_DIR"
cb_test_summary
