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

# Default: no running next process, so a real one on this machine cannot
# influence the suite. Tests set DEV_STUB_CWDS (newline-separated physical paths).
DEV_STUB_CWDS=""
_dev_running_next_dirs() { [[ -z "$DEV_STUB_CWDS" ]] || printf '%s\n' "$DEV_STUB_CWDS"; return 0; }

# Age every entry (files, subdirectories and the dir itself) far into the past.
age_tree() { find "$1" -exec touch -t 202001010000 {} +; }

BASE_DIR="$(mktempdir)"
INACTIVE_DAYS=30
CB_ALLOWED_ROOTS=("$BASE_DIR")

# active project: a fresh git repo
mkdir -p "$BASE_DIR/active/node_modules/x" "$BASE_DIR/active/.next"
( cd "$BASE_DIR/active" && git init -q && git config user.email t@t && git config user.name t \
    && echo hi > a.txt && git add a.txt && git commit -qm init )
echo data > "$BASE_DIR/active/node_modules/x/f"
mkdir -p "$BASE_DIR/active/.next/sub"
echo cache > "$BASE_DIR/active/.next/c"
echo cache > "$BASE_DIR/active/.next/sub/c"
age_tree "$BASE_DIR/active/.next"   # old, deletable build cache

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

# --- .next in-use guard (recent mtime or a running next process) ---
make_next() { # project -> project/.next with content, aged unless $2 = fresh
  mkdir -p "$BASE_DIR/$1/.next/sub"
  head -c 100000 /dev/zero > "$BASE_DIR/$1/.next/sub/c"
  [[ "${2:-}" == fresh ]] || age_tree "$BASE_DIR/$1/.next"
}
make_next fresh fresh
make_next busy
mkdir -p "$BASE_DIR/busy/sub" "$BASE_DIR/busy2"
busy_phys="$(cd "$BASE_DIR/busy" && pwd -P)"
busy2_phys="$(cd "$BASE_DIR/busy2" && pwd -P)"
# Precondition: BASE_DIR is logical (/var/...) while lsof reports physical
# (/private/var/...). If this fails the busy tests lose their discriminating power.
assert_success test "$BASE_DIR" != "$(cd "$BASE_DIR" && pwd -P)"

DEV_STUB_CWDS=""
scan="$(developer_scan)"; scan_auto="$(developer_scan auto)"
assert_fail grep -q "$BASE_DIR/fresh/.next" <<< "$scan"        # fresh .next skipped
assert_fail grep -q "$BASE_DIR/fresh/.next" <<< "$scan_auto"   # ... also in auto mode
assert_contains "$scan" "$BASE_DIR/busy/.next" "aged idle .next listed (no process)"
assert_contains "$scan_auto" "$BASE_DIR/busy/.next" "aged idle .next listed in auto (no process)"

DEV_STUB_CWDS="$busy_phys"
scan="$(developer_scan)"; scan_auto="$(developer_scan auto)"
assert_fail grep -q "$BASE_DIR/busy/.next" <<< "$scan"         # running next in project
assert_fail grep -q "$BASE_DIR/busy/.next" <<< "$scan_auto"
assert_contains "$scan" "$BASE_DIR/active/.next" "other aged .next still listed while busy exists"
assert_contains "$scan_auto" "$BASE_DIR/active/.next" "other aged .next still listed in auto while busy exists"

DEV_STUB_CWDS="$busy_phys/sub"
scan="$(developer_scan)"
assert_fail grep -q "$BASE_DIR/busy/.next" <<< "$scan"         # cwd below project counts

DEV_STUB_CWDS="$busy2_phys"
scan="$(developer_scan)"
assert_contains "$scan" "$BASE_DIR/busy/.next" "cwd in sibling busy2 does not protect busy"
DEV_STUB_CWDS=""

# The recent-mtime rule uses a 60-minute window: 30 minutes old is still in use, 90 minutes old is not.
age_tree_minutes() { find "$1" -exec touch -t "$(date -v-"$2"M +%Y%m%d%H%M)" {} +; }
make_next half_hour fresh; age_tree_minutes "$BASE_DIR/half_hour/.next" 30
make_next ninety fresh; age_tree_minutes "$BASE_DIR/ninety/.next" 90
scan="$(developer_scan)"
assert_fail grep -q "$BASE_DIR/half_hour/.next" <<< "$scan"   # changed 30 min ago -> skipped
assert_contains "$scan" "$BASE_DIR/ninety/.next" ".next changed 90 min ago is listed"

# The process pattern must match how next builds and servers show up in the process table.
for cmdline in "next-server (v16.4.1)" "next-build (v16.4.1)" "node /p/node_modules/.bin/next dev" \
    "node /p/node_modules/.bin/next" "sh -c next build" "npm exec next start"; do
  assert_success grep -Eq "$DEV_NEXT_PROCESS_PATTERN" <<< "$cmdline"
done
for cmdline in "node server.js" "vim next.config.js" "nextcloud --background"; do
  assert_fail grep -Eq "$DEV_NEXT_PROCESS_PATTERN" <<< "$cmdline"
done

# developer_clean re-checks right before deleting.
make_next cbusy; make_next cfresh fresh; make_next cidle
cbusy_phys="$(cd "$BASE_DIR/cbusy" && pwd -P)"
DEV_STUB_CWDS="$cbusy_phys"
freed="$(developer_clean "$BASE_DIR/cbusy/.next")"
assert_eq "0" "$freed" "clean: busy .next frees 0"
assert_success test -d "$BASE_DIR/cbusy/.next"
DEV_STUB_CWDS=""
freed="$(developer_clean "$BASE_DIR/cfresh/.next")"
assert_eq "0" "$freed" "clean: fresh .next frees 0"
assert_success test -d "$BASE_DIR/cfresh/.next"
freed="$(developer_clean "$BASE_DIR/cidle/.next")"
assert_success test "$freed" -gt 0
assert_fail test -d "$BASE_DIR/cidle/.next"

# Real _dev_running_next_dirs with PATH stubs; the file-level stub is replaced by re-sourcing.
real_running_dirs() { # pgrep-pids lsof-lines -> stdout of the function; exit code of the subshell
  (
    set -euo pipefail   # the callers' errexit; this test file runs without -e
    export PATH="$DIR/stubs:$PATH" PGREP_STUB_PIDS="$1" LSOF_STUB_CWDS="$2"
    unset -f _dev_running_next_dirs   # drop the file-level stub; test the real one
    # shellcheck source=lib/cleaners/developer.sh
    source "$DIR/../lib/cleaners/developer.sh"
    _dev_running_next_dirs
  )
}
out="$(real_running_dirs "" "")"; rc=$?
assert_eq "0:" "$rc:$out" "real: no pgrep match -> empty, rc 0"
out="$(real_running_dirs "111" "")"; rc=$?
assert_eq "0:" "$rc:$out" "real: vanished PID -> skipped, rc 0"
out="$(real_running_dirs "111" "111 /some/proj")"; rc=$?
assert_eq "0:/some/proj" "$rc:$out" "real: one match -> its cwd"
out="$(real_running_dirs "111 222" "222 /live/proj")"; rc=$?
assert_eq "0:/live/proj" "$rc:$out" "real: first PID vanished, second live -> second cwd, rc 0"
assert_fail env LSOF_STUB_CWDS="111 /p" "$DIR/stubs/lsof" -a -p 111 -d cwd -Fn
assert_success env LSOF_STUB_CWDS="111 /p" "$DIR/stubs/lsof" -b -w -a -p 111 -d cwd -Fn

# clean only the .next, verify it's gone and node_modules survives
developer_clean "$BASE_DIR/active/.next" >/dev/null
assert_fail test -d "$BASE_DIR/active/.next"
assert_success test -d "$BASE_DIR/active/node_modules"

rm -rf "$BASE_DIR"
cb_test_summary
