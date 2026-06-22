#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"
# shellcheck source=lib/safety.sh
source "$DIR/../lib/safety.sh"

root="$(mktempdir)"
CB_ALLOWED_ROOTS=("$root")

mkdir -p "$root/proj/node_modules"
assert_success safe_rm "$root/proj/node_modules"
assert_fail test -d "$root/proj/node_modules"   # actually deleted

# refusals (must delete nothing, return non-zero)
assert_fail safe_rm ""                            # empty
assert_fail safe_rm "$root"                       # equals a root
assert_fail safe_rm "$root/"                       # equals a root WITH trailing slash
assert_fail safe_rm "/etc"                        # outside roots
mkdir -p "$root/proj2"
assert_fail safe_rm "$root/../$(basename "$root")/proj2"  # contains ..
assert_success test -d "$root/proj2"              # survived

# symlink escape: a symlink under root pointing outside must be refused
outside="$(mktempdir)"; mkdir -p "$outside/secret"
ln -s "$outside/secret" "$root/link"
assert_fail safe_rm "$root/link"                  # refused (is a symlink itself)
assert_success test -d "$outside/secret"          # target untouched

# parent-symlink escape: a real dir reached THROUGH a symlinked parent is refused
mkdir -p "$outside/sub"
ln -s "$outside" "$root/extlink"                  # symlinked parent pointing outside
assert_fail safe_rm "$root/extlink/sub"           # resolves to $outside/sub -> outside roots
assert_success test -d "$outside/sub"             # target untouched
rm -rf "$outside"

# lock: live owner blocks; dead-PID recovers at once; OLD empty recovers; YOUNG empty blocks (race-safe)
lock="$root/.lock"
mkdir "$lock"; echo 999999 > "$lock/pid"          # held by a dead PID -> stale
assert_success with_lock "$lock" true             # recovered immediately
assert_fail test -d "$lock"                        # released after run
mkdir "$lock"; touch -t 202001010000 "$lock"      # OLD empty lock = crash long ago
assert_success with_lock "$lock" true             # old + empty -> stale -> recovered
assert_fail test -d "$lock"
mkdir "$lock"                                      # YOUNG empty lock = another acquirer mid-flight
assert_fail with_lock "$lock" true                # must block (no TOCTOU race)
rm -rf "$lock"
mkdir "$lock"; echo "$$" > "$lock/pid"            # held by THIS live process
assert_fail with_lock "$lock" true                # blocked
rm -rf "$lock"
rm -rf "$root"
cb_test_summary
