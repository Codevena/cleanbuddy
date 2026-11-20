#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"
source "$DIR/../lib/measure.sh"
source "$DIR/../lib/safety.sh"
source "$DIR/../lib/cleaners/developer.sh"
source "$DIR/../lib/cleaners/caches.sh"

fixture="$(mktempdir)"
trap 'rm -rf "$fixture"' EXIT
BASE_DIR="$fixture/projects"
mkdir -p "$BASE_DIR"
for suffix in $'one\ntwo' $'one\ttwo' 'one..two'; do
  mkdir "$BASE_DIR/$suffix"
  assert_eq "" "$(printf '%s\0' "$BASE_DIR/$suffix" | parallel_du_kb)" "unrepresentable or refused entry omitted"
done
mkdir "$BASE_DIR/ordinary directory"
assert_contains "$(printf '%s\0' "$BASE_DIR/ordinary directory" | parallel_du_kb)" "$BASE_DIR/ordinary directory"

safe_rm() { touch "$fixture/dispatched"; }
developer_clean "$BASE_DIR/ordinary directory" >/dev/null
assert_fail test -e "$fixture/dispatched"
rm -f "$fixture/dispatched"
caches_clean "$BASE_DIR/ordinary directory" >/dev/null
assert_fail test -e "$fixture/dispatched"
assert_eq "" "$(HOME="$BASE_DIR/"$'one\ntwo' bash -c 'source "$1"; mkdir -p "$HOME/Library/Caches/trivy"; caches_paths' _ "$DIR/../lib/cleaners/caches.sh")" "cache paths with delimiters withheld"

git init -q "$fixture/repo"
git -C "$fixture/repo" -c user.name=test -c user.email=test@invalid commit -q --allow-empty -m fixture
git -C "$fixture/repo" worktree add -q --detach "$BASE_DIR/linked"
mkdir -p "$BASE_DIR/linked/packages/app/node_modules"
assert_fail developer_project_inactive "$BASE_DIR/linked" 30
assert_eq "$BASE_DIR/linked" "$(_dev_project_of "$BASE_DIR/linked/packages/app/node_modules")"
mkdir "$BASE_DIR/group"
git -C "$fixture/repo" worktree add -q --detach "$BASE_DIR/group/package"
mkdir "$BASE_DIR/group/package/node_modules"
assert_fail _dev_modules_inactive "$BASE_DIR/group" "$BASE_DIR/group/package/node_modules" 30

check_kernel_lock() {
  python3 -I -c 'import fcntl,sys
with open(sys.argv[1], "a") as lock:
 try: fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
 except BlockingIOError: sys.exit(0)
 sys.exit(1)' "$fixture/lock.guard"
}
assert_success with_lock "$fixture/lock" check_kernel_lock
assert_success /usr/bin/python3 -I -B "$DIR/check_pinned_parent.py" "$fixture"
cb_test_summary
