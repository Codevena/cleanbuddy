# Cleanbuddy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build Cleanbuddy — a modular Bash disk-cleanup tool with a gum TUI for manual use plus a launchd watcher for an automatic "Frühjahrsputz".

**Architecture:** Small, single-responsibility Bash modules under `lib/`. A uniform cleaner contract (`<name>_scan` emits candidate lines, `<name>_clean` deletes/acts and reports freed KB) lets one orchestrator (`cleanbuddy.sh`) and one watcher (`cleanbuddy-watch.sh`) treat every cleaner identically. All sizes come from `du` (real blocks), never `ls`. Deletion goes exclusively through a guarded `safe_rm`.

**Tech Stack:** Bash (macOS, zsh login shell), gum 0.17.0 (TUI), `bc`/`jq` (already present), `osascript` (notifications), launchd (scheduling), shellcheck (static analysis). Tests run on a self-contained pure-Bash harness (no bats dependency).

## Global Constraints

These apply to **every** task:

- **Runtime bash ≥ 4.** `/usr/bin/env bash` resolves to Homebrew `/opt/homebrew/bin/bash` 5.x here; `/bin/bash` is 3.2 and lacks `declare -A`/`mapfile`. Avoid `declare -A` and `${var^^}` (use parallel arrays and `tr` for case). The launchd plist invokes the bash resolved via `command -v bash`, **never** `/bin/bash`. Entrypoints (`cleanbuddy.sh`, `cleanbuddy-watch.sh`) start with a guard: `(( ${BASH_VERSINFO[0]:-0} >= 4 )) || { echo "Cleanbuddy braucht bash >= 4 (brew install bash)"; exit 1; }`.
- **Free space via `df -Pk`** (POSIX `-P` = one line per entry, no wrapping on long device names), column 4 = Available KB.
- **Paths:** scanning is space-safe (`find -print0` + `read -r -d ''`). Paths containing a literal newline **or TAB** are skipped (pathological; the TAB-delimited candidate format cannot represent them). Deletion resolves symlinks across the whole path (`cd … && pwd -P`) and re-checks the resolved path against the resolved allow-roots.
- **Sizes via `du -sk` (KB), never `ls`.** `Docker.raw` is sparse: 460 GB apparent vs. 62 GB real.
- **Every script starts with** `#!/usr/bin/env bash` and `set -euo pipefail`. Library files (`lib/*.sh`, `config.sh`) are *sourced* — they set `set -euo pipefail` only in their own executable test/standalone context, not at source time (sourcing into `set -e` callers is fine; do NOT re-`set +e`). Use `export LC_NUMERIC=C` wherever `bc`/`printf` format numbers.
- **No `timeout`/`gtimeout` on this machine.** Any bounded external call uses the pure-Bash `run_with_timeout` helper from `lib/docker.sh`.
- **Deletion only via `safe_rm`** (lib/safety.sh). Never a bare `rm -rf` on a variable.
- **Candidate line format (TAB-separated):** `kb \t path \t label \t flags`
  - `kb` = integer kilobytes (from `du -sk`)
  - `path` = absolute path the cleaner acts on (or a stable identifier for command cleaners)
  - `label` = human description shown in the TUI
  - `flags` = comma-separated subset of: `auto` (auto-eligible, pre-selected), `manual` (manual only, not pre-selected), `guarded` (needs an extra red confirm, e.g. Docker)
- **Cleaner contract** — each `lib/cleaners/<name>.sh` defines:
  - `<NAME>_TITLE` (string), `<NAME>_AUTO` (`yes`|`no`)
  - `<name>_scan` → prints candidate lines to stdout (no deletion)
  - `<name>_clean <path>...` → acts on the given paths, prints total freed KB to stdout
- **Config & state dir:** `${XDG_CONFIG_HOME:-$HOME/.config}/cleanbuddy/` holds `config`, `history.log`, `.lock`.
- **Defaults:** `THRESHOLD_GB=25`, `INACTIVE_DAYS=30`, `BASE_DIR="$HOME/Developer"`, `WATCH_HOUR=13`, all `ENABLE_*=true`.
- **launchd label / plist:** `com.codevena.cleanbuddy.watch`.
- **Commits:** plain messages, no author/co-author trailer (per repo convention). Commit at the end of each task only.
- **Every task ends by running** `shellcheck` on the files it touched and `bash tests/run.sh` — both must be clean before commit.

---

### Task 1: Test harness + `lib/measure.sh`

**Files:**
- Create: `tests/helpers.sh`, `tests/run.sh`, `tests/test_measure.sh`, `lib/measure.sh`, `.gitignore`

**Interfaces:**
- Produces: `format_kb <kb>` → human string (`1.0G`/`512M`/`200K`); `dir_size_kb <path>` → KB (0 if missing); `free_space_kb [path]` → KB available on the volume; `free_space_gb [path]` → integer GB.

- [ ] **Step 1: Write `.gitignore`**

```gitignore
.review/
*.log
.DS_Store
```

- [ ] **Step 2: Write the test harness `tests/helpers.sh`**

```bash
#!/usr/bin/env bash
# Minimal dependency-free test helpers. Each tests/test_*.sh sources this,
# runs asserts, then calls cb_test_summary (which sets the exit code).
CB_TEST_COUNT=0
CB_TEST_FAILURES=0

_cb_pass() { printf '  ok  %s\n' "$1"; }
_cb_fail() { CB_TEST_FAILURES=$((CB_TEST_FAILURES + 1)); printf '  NOT %s\n' "$1" >&2; }

assert_eq() { # expected actual [msg]
  CB_TEST_COUNT=$((CB_TEST_COUNT + 1))
  if [[ "$1" == "$2" ]]; then _cb_pass "${3:-eq}"; else _cb_fail "${3:-eq}: expected [$1] got [$2]"; fi
}
assert_contains() { # haystack needle [msg]
  CB_TEST_COUNT=$((CB_TEST_COUNT + 1))
  if [[ "$1" == *"$2"* ]]; then _cb_pass "${3:-contains}"; else _cb_fail "${3:-contains}: [$1] lacks [$2]"; fi
}
assert_success() { CB_TEST_COUNT=$((CB_TEST_COUNT + 1)); if "$@" >/dev/null 2>&1; then _cb_pass "success: $*"; else _cb_fail "success: $* (exit $?)"; fi; }
assert_fail()    { CB_TEST_COUNT=$((CB_TEST_COUNT + 1)); if "$@" >/dev/null 2>&1; then _cb_fail "fail: $* (expected non-zero)"; else _cb_pass "fail: $*"; fi; }
mktempdir() { mktemp -d "${TMPDIR:-/tmp}/cleanbuddy.XXXXXX"; }
cb_test_summary() { printf '%d checks, %d failures\n' "$CB_TEST_COUNT" "$CB_TEST_FAILURES"; [[ "$CB_TEST_FAILURES" -eq 0 ]]; }
```

- [ ] **Step 3: Write the runner `tests/run.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail=0
for f in "$DIR"/test_*.sh; do
  printf '\n== %s ==\n' "$(basename "$f")"
  bash "$f" || fail=1
done
if [[ $fail -eq 0 ]]; then printf '\nALL PASS\n'; else printf '\nFAILURES\n'; exit 1; fi
```

- [ ] **Step 4: Write the failing test `tests/test_measure.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"
source "$DIR/../lib/measure.sh"

assert_eq "$(format_kb 1048576)" "1.0G" "1G"
assert_eq "$(format_kb 524288)" "512M" "512M"
assert_eq "$(format_kb 200)" "200K" "200K"

tmp="$(mktempdir)"; mkdir -p "$tmp/sub"; printf 'x%.0s' {1..4096} > "$tmp/sub/f"
kb="$(dir_size_kb "$tmp")"
assert_success test "$kb" -ge 4
assert_eq "$(dir_size_kb "$tmp/does-not-exist")" "0" "missing dir is 0"
assert_success test "$(free_space_gb /)" -ge 0
rm -rf "$tmp"
cb_test_summary
```

- [ ] **Step 5: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`lib/measure.sh` does not exist).

- [ ] **Step 6: Implement `lib/measure.sh`**

```bash
#!/usr/bin/env bash
# Size & free-space measurement. SOURCE this file. All sizes are KB (du -sk).
export LC_NUMERIC=C

format_kb() { # kb -> human
  local kb="$1"
  if [[ "$kb" -ge 1048576 ]]; then printf '%.1fG' "$(echo "scale=1; $kb/1048576" | bc)"
  elif [[ "$kb" -ge 1024 ]]; then printf '%.0fM' "$(echo "scale=0; $kb/1024" | bc)"
  else printf '%dK' "$kb"; fi
}

dir_size_kb() { # path -> KB (always numeric, always exit 0)
  # `du` often exits non-zero on permission-denied subdirs while still printing a
  # usable total; we tolerate that so a sourced caller under `set -e` never crashes.
  local p="$1" kb
  [[ -e "$p" ]] || { echo 0; return 0; }
  kb="$(du -sk "$p" 2>/dev/null | cut -f1)"
  [[ "$kb" =~ ^[0-9]+$ ]] || kb=0
  echo "$kb"
}

free_space_kb() { # [path] -> KB available (always numeric, always exit 0)
  # -P (POSIX) forces one line per entry; col 4 = Available KB. Avoids wrapping
  # on long device names that would break NR==2/$4 parsing.
  local p="${1:-$HOME}" kb
  kb="$(df -Pk "$p" 2>/dev/null | awk 'NR==2 {print $4}')"
  [[ "$kb" =~ ^[0-9]+$ ]] || kb=0
  echo "$kb"
}

free_space_gb() { # [path] -> integer GB
  local kb; kb="$(free_space_kb "${1:-$HOME}")"
  [[ "$kb" =~ ^[0-9]+$ ]] || kb=0   # guard empty -> no "operand expected" arithmetic error
  echo $(( kb / 1048576 ))
}
```

- [ ] **Step 7: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS (`ALL PASS`).

- [ ] **Step 8: Static check + commit**

```bash
chmod +x tests/run.sh
shellcheck lib/measure.sh tests/*.sh
git add .gitignore lib/measure.sh tests/
git commit -m "Add test harness and measure module"
```

---

### Task 2: `lib/safety.sh` — guarded deletion + locking

**Files:**
- Create: `lib/safety.sh`, `tests/test_safety.sh`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `CB_ALLOWED_ROOTS` (array) — caller sets the roots under which deletion is permitted.
  - `safe_rm <path>` → returns 0 and deletes only if `path` is non-empty, absolute, contains no `..` segment, is an existing directory, and lies strictly *under* one of `CB_ALLOWED_ROOTS` (never equal to a root). Otherwise prints an error to stderr and returns 1 (deletes nothing).
  - `with_lock <lockfile> <cmd...>` → runs `cmd` while holding an exclusive lock; returns **75** immediately if the lock is already held (distinct from the command's own exit code), otherwise the command's exit code.

- [ ] **Step 1: Write the failing test `tests/test_safety.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"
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
```

- [ ] **Step 2: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`lib/safety.sh` missing).

- [ ] **Step 3: Implement `lib/safety.sh`**

```bash
#!/usr/bin/env bash
# Guarded deletion + locking. SOURCE this file.
CB_ALLOWED_ROOTS=("${CB_ALLOWED_ROOTS[@]:-}")

_cb_under_root() { # path root -> 0 if path is strictly under root
  local path="$1" root="$2"
  [[ -n "$root" ]] || return 1
  [[ "$path" == "$root"/* ]] || return 1
  return 0
}

safe_rm() { # path
  local p="$1" r root ok=1 realp realroot
  [[ -n "$p" ]]            || { echo "safe_rm: empty path refused" >&2; return 1; }
  [[ "$p" == /* ]]        || { echo "safe_rm: non-absolute path refused: $p" >&2; return 1; }
  [[ "$p" != *".."* ]]    || { echo "safe_rm: path contains '..' refused: $p" >&2; return 1; }
  # normalize: strip trailing slashes so "/root/" cannot bypass the equality check
  while [[ "$p" == */ && "$p" != "/" ]]; do p="${p%/}"; done
  [[ ! -L "$p" ]]         || { echo "safe_rm: refusing to delete a symlink: $p" >&2; return 1; }
  [[ -d "$p" ]]           || { echo "safe_rm: not a directory: $p" >&2; return 1; }
  # Resolve symlinks across the WHOLE path (parents included) via `cd … && pwd -P`
  # and re-check against the resolved roots, so a symlinked parent cannot escape
  # the allowlist. (macOS has no reliable `realpath`; pwd -P resolves links.)
  realp="$(cd "$p" 2>/dev/null && pwd -P)" || { echo "safe_rm: cannot resolve: $p" >&2; return 1; }
  for r in "${CB_ALLOWED_ROOTS[@]}"; do
    root="$r"; while [[ "$root" == */ && "$root" != "/" ]]; do root="${root%/}"; done
    realroot="$(cd "$root" 2>/dev/null && pwd -P)" || continue
    [[ "$realp" == "$realroot" ]] && { echo "safe_rm: refusing to delete a root: $realp" >&2; return 1; }
    if _cb_under_root "$realp" "$realroot"; then ok=0; break; fi
  done
  [[ "$ok" -eq 0 ]] || { echo "safe_rm: path outside allowed roots: $p" >&2; return 1; }
  rm -rf "$realp"
}

# Lock via mkdir + pidfile. Releases immediately after the command (no trap
# reliance). Recovery: a DEAD-PID lock is stolen at once; an EMPTY pidfile is
# only treated as stale once the lock is older than STALE_SECS — so two racing
# acquirers can't both see "empty -> stale" and both proceed (TOCTOU-safe),
# while a real crash (which leaves an empty lock) still self-heals after an hour.
# Returns 75 when the lock cannot be acquired; otherwise the command's exit code.
with_lock() { # lockfile cmd...
  local lock="$1"; shift
  local STALE_SECS=3600
  if ! mkdir "$lock" 2>/dev/null; then
    local opid now mtime age
    opid="$(cat "$lock/pid" 2>/dev/null || echo "")"
    if [[ -n "$opid" ]] && kill -0 "$opid" 2>/dev/null; then
      echo "with_lock: already locked: $lock" >&2; return 75            # live owner
    elif [[ -z "$opid" ]]; then
      now="$(date +%s)"; mtime="$(stat -f '%m' "$lock" 2>/dev/null || echo "$now")"
      age=$(( now - mtime ))
      if (( age < STALE_SECS )); then
        echo "with_lock: already locked: $lock" >&2; return 75          # young + empty: acquiring
      fi
    fi
    # dead PID, or old + empty -> stale: steal it
    rm -rf "$lock"
    mkdir "$lock" 2>/dev/null || { echo "with_lock: already locked: $lock" >&2; return 75; }
  fi
  echo "$$" > "$lock/pid"
  local rc=0
  "$@" || rc=$?
  rm -rf "$lock"
  return "$rc"
}
```

- [ ] **Step 4: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS.

- [ ] **Step 5: Static check + commit**

```bash
shellcheck lib/safety.sh tests/test_safety.sh
git add lib/safety.sh tests/test_safety.sh
git commit -m "Add guarded safe_rm and locking"
```

---

### Task 3: `config.sh` — defaults, user overrides, history

**Files:**
- Create: `config.sh`, `tests/test_config.sh`

**Interfaces:**
- Produces:
  - `cb_load_config` → sets defaults, creates `$CB_CONFIG_DIR`, sources `$CB_CONFIG_FILE` if present (user values override defaults), sets `CB_ALLOWED_ROOTS`.
  - Globals after load: `THRESHOLD_GB`, `INACTIVE_DAYS`, `BASE_DIR`, `WATCH_HOUR`, `ENABLE_DEVELOPER/PNPM/CACHES/DOCKER`, `CB_CONFIG_DIR`, `CB_CONFIG_FILE`, `CB_HISTORY_FILE`, `CB_LOCK_FILE`.
  - `cb_history_append <mode> <freed_kb> <before_kb> <after_kb>` → appends one line.
  - `cb_history_last` → prints last history line (empty if none).
  - `cb_history_last_human` → relative form for the menu, e.g. `vor 3 Tagen, 9.1G frei gemacht` (depends on `format_kb`).

- [ ] **Step 1: Write the failing test `tests/test_config.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"

export XDG_CONFIG_HOME="$(mktempdir)"
source "$DIR/../lib/measure.sh"   # format_kb, used by cb_history_last_human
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

rm -rf "$XDG_CONFIG_HOME"
cb_test_summary
```

- [ ] **Step 2: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`config.sh` missing).

- [ ] **Step 3: Implement `config.sh`**

```bash
#!/usr/bin/env bash
# Config + history state. SOURCE this file, then call cb_load_config.

cb_load_config() {
  THRESHOLD_GB=25
  INACTIVE_DAYS=30
  BASE_DIR="$HOME/Developer"
  WATCH_HOUR=13
  ENABLE_DEVELOPER=true
  ENABLE_PNPM=true
  ENABLE_CACHES=true
  ENABLE_DOCKER=true

  CB_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/cleanbuddy"
  CB_CONFIG_FILE="$CB_CONFIG_DIR/config"
  CB_HISTORY_FILE="$CB_CONFIG_DIR/history.log"
  CB_LOCK_FILE="$CB_CONFIG_DIR/.lock"
  mkdir -p "$CB_CONFIG_DIR"

  if [[ -f "$CB_CONFIG_FILE" ]]; then
    # The config is a sourced shell file (by design). Source it only if it is
    # owned by us AND not group/world-writable — otherwise another user could
    # inject code that runs as us.
    local perm; perm="$(stat -f '%Lp' "$CB_CONFIG_FILE" 2>/dev/null || echo 600)"
    if [[ ! -O "$CB_CONFIG_FILE" ]]; then
      echo "cleanbuddy: $CB_CONFIG_FILE gehört nicht dir — wird ignoriert." >&2
    elif [[ "${perm: -1}" =~ [2367] || "${perm: -2:1}" =~ [2367] ]]; then
      echo "cleanbuddy: $CB_CONFIG_FILE ist group/world-writable — wird ignoriert (chmod 600)." >&2
    else
      # shellcheck disable=SC1090
      source "$CB_CONFIG_FILE"
    fi
  fi

  # Normalize BASE_DIR (strip trailing slashes) so `dirname` comparisons such as
  # the orphan-node_modules check `[[ $proj == $BASE_DIR ]]` are stable.
  while [[ "$BASE_DIR" == */ && "$BASE_DIR" != "/" ]]; do BASE_DIR="${BASE_DIR%/}"; done

  # Deletion is only ever allowed strictly UNDER these roots (never a root itself).
  # Xcode root is the PARENT of DerivedData so that DerivedData — a deletion
  # target — is a child and therefore deletable.
  CB_ALLOWED_ROOTS=(
    "$BASE_DIR"
    "$HOME/Library/Caches"
    "$HOME/Library/Developer/Xcode"
  )
}

cb_history_append() { # mode freed_kb before_kb after_kb
  printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "$1" "$2" "$3" "$4" >> "$CB_HISTORY_FILE"
}

cb_history_last() { [[ -f "$CB_HISTORY_FILE" ]] && tail -n 1 "$CB_HISTORY_FILE" || true; }

# Relative form for the menu, e.g. "vor 3 Tagen, 9.1G frei gemacht".
# (format_kb comes from measure.sh, sourced before config.sh in the entrypoints.)
cb_history_last_human() {
  local line ts freed when now days
  line="$(cb_history_last)"; [[ -n "$line" ]] || return 0
  ts="$(printf '%s' "$line" | cut -f1)"; freed="$(printf '%s' "$line" | cut -f3)"
  when="$(date -j -f '%Y-%m-%dT%H:%M:%S' "$ts" +%s 2>/dev/null || echo 0)"
  now="$(date +%s)"
  if [[ "$when" -eq 0 ]]; then printf '%s' "$ts"; return 0; fi
  days=$(( (now - when) / 86400 ))
  printf 'vor %d Tagen, %s frei gemacht' "$days" "$(format_kb "$freed")"
}
```

- [ ] **Step 4: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS.

- [ ] **Step 5: Static check + commit**

```bash
shellcheck config.sh tests/test_config.sh
git add config.sh tests/test_config.sh
git commit -m "Add config and history module"
```

---

### Task 4: `lib/report.sh` — bars + candidate rendering

**Files:**
- Create: `lib/report.sh`, `tests/test_report.sh`

**Interfaces:**
- Consumes: `format_kb` (measure.sh).
- Produces:
  - `bar <val> <max> [width]` → prints a block bar (≤ width chars), min 1 block if val>0.
  - `sum_kb` → reads candidate lines on stdin, prints total KB.
  - `render_candidates <title> [top_n]` → reads candidate lines on stdin, prints a sorted (desc) human table: top N rows `format_kb  label` + bar, then `... und N weitere (size)`.

- [ ] **Step 1: Write the failing test `tests/test_report.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"
source "$DIR/../lib/measure.sh"
source "$DIR/../lib/report.sh"

assert_eq "$(bar 10 10 4)" "████" "full bar"
assert_eq "$(bar 0 10 4)" "" "empty bar"
assert_contains "$(bar 1 1000 20)" "█" "min one block"

lines=$'2048\t/a\tProject A\tauto\n1024\t/b\tProject B\tauto\n512\t/c\tProject C\tauto'
assert_eq "$(printf '%s' "$lines" | sum_kb)" "3584" "sum"

out="$(printf '%s' "$lines" | render_candidates "Test" 2)"
assert_contains "$out" "Project A" "shows biggest"
assert_contains "$out" "weitere" "summarizes the rest"
cb_test_summary
```

- [ ] **Step 2: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`lib/report.sh` missing).

- [ ] **Step 3: Implement `lib/report.sh`**

```bash
#!/usr/bin/env bash
# Presentation helpers. SOURCE this file. Depends on measure.sh (format_kb).
export LC_NUMERIC=C

bar() { # val max [width]
  local val="$1" max="$2" width="${3:-20}" filled i out=''
  [[ "$max" -gt 0 ]] || return 0
  filled=$(( val * width / max ))
  [[ "$filled" -eq 0 && "$val" -gt 0 ]] && filled=1
  for (( i = 0; i < filled; i++ )); do out+='█'; done   # pure bash, no seq
  printf '%s' "$out"
}

sum_kb() { # stdin: candidate lines -> total KB
  awk -F'\t' '{s+=$1} END {print s+0}'
}

render_candidates() { # title [top_n]   (stdin: candidate lines)
  local title="$1" top_n="${2:-15}"
  local sorted; sorted="$(sort -t$'\t' -k1,1 -rn)"
  [[ -n "$sorted" ]] || { printf '%s — nichts gefunden\n' "$title"; return 0; }
  local total max
  total="$(printf '%s\n' "$sorted" | sum_kb)"
  max="$(printf '%s\n' "$sorted" | head -1 | cut -f1)"
  printf '%s — %s gesamt\n' "$title" "$(format_kb "$total")"
  local shown=0 rest_kb=0 rest_n=0 kb path label flags
  while IFS=$'\t' read -r kb path label flags; do
    if [[ "$shown" -lt "$top_n" ]]; then
      printf '  %-8s %-34s %s\n' "$(format_kb "$kb")" "$label" "$(bar "$kb" "$max")"
      shown=$((shown + 1))
    else
      rest_kb=$((rest_kb + kb)); rest_n=$((rest_n + 1))
    fi
  done <<< "$sorted"
  [[ "$rest_n" -gt 0 ]] && printf '  ... und %d weitere (%s)\n' "$rest_n" "$(format_kb "$rest_kb")"
}
```

- [ ] **Step 4: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS.

- [ ] **Step 5: Static check + commit**

```bash
shellcheck lib/report.sh tests/test_report.sh
git add lib/report.sh tests/test_report.sh
git commit -m "Add report/bar rendering module"
```

---

### Task 5: `lib/cleaners/developer.sh` — .next + node_modules with active/inactive detection

**Files:**
- Create: `lib/cleaners/developer.sh`, `tests/test_developer.sh`

**Interfaces:**
- Consumes: `dir_size_kb` (measure.sh), `safe_rm` (safety.sh), `BASE_DIR`, `INACTIVE_DAYS`.
- Produces:
  - `DEVELOPER_TITLE`, `DEVELOPER_AUTO="yes"`.
  - `developer_project_inactive <dir> <days>` → 0 if the project's last change is older than `days` (git: last commit time; non-git: newest source-file mtime, excluding node_modules/.next/.git).
  - `developer_scan` → candidate lines. Every `.next` → flags `auto`. `node_modules` of an inactive project → `auto`; of an active project → `manual` (label suffixed `(aktiv)`).
  - `developer_clean <path>...` → `safe_rm` each, prints freed KB (sum of pre-deletion sizes).

- [ ] **Step 1: Write the failing test `tests/test_developer.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"
source "$DIR/../lib/measure.sh"
source "$DIR/../lib/safety.sh"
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
```

- [ ] **Step 2: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`lib/cleaners/developer.sh` missing).

- [ ] **Step 3: Implement `lib/cleaners/developer.sh`**

```bash
#!/usr/bin/env bash
# Cleaner: .next caches + node_modules under BASE_DIR. SOURCE this file.
DEVELOPER_TITLE="Developer (.next + node_modules)"
DEVELOPER_AUTO="yes"

developer_project_inactive() { # dir days -> 0 if inactive
  # Inactive only if ALL activity signals are old: max(last commit, newest
  # working-tree source mtime). This avoids auto-deleting node_modules of a
  # project with uncommitted work or a fresh `git init` (no commits yet).
  local dir="$1" days="$2" cutoff now commit_ct file_mt last
  now="$(date +%s)"
  cutoff=$(( now - days * 86400 ))
  commit_ct=0
  if [[ -d "$dir/.git" ]]; then
    commit_ct="$(git -C "$dir" log -1 --format=%ct 2>/dev/null || echo 0)"
    [[ -z "$commit_ct" ]] && commit_ct=0
  fi
  # newest mtime among source files (skip heavy/irrelevant dirs).
  # `|| true`: `head -1` closes the pipe early (SIGPIPE upstream) AND BSD xargs
  # runs `stat` once even with no input — either makes the pipeline non-zero
  # under pipefail, which would abort a `set -e` caller. Tolerate both.
  file_mt="$(find "$dir" \( -name node_modules -o -name .next -o -name .git \) -prune -o -type f -print0 2>/dev/null \
    | xargs -0 stat -f '%m' 2>/dev/null | sort -rn | head -1 || true)"
  [[ "$file_mt" =~ ^[0-9]+$ ]] || file_mt=0
  last=$(( commit_ct > file_mt ? commit_ct : file_mt ))
  [[ "$last" -lt "$cutoff" ]]
}

# project root = the dir containing the .next/node_modules' parent project
_dev_project_of() { # path(.next or node_modules) -> nearest project dir under BASE_DIR
  dirname "$1"
}

developer_scan() {
  local d proj kb
  # .next dirs (skip those nested in node_modules). NUL-delimited = space-safe;
  # skip any path with a literal newline (cannot fit the TAB-line format).
  while IFS= read -r -d '' d; do
    [[ "$d" == *$'\n'* || "$d" == *$'\t'* ]] && continue   # TAB/newline break the candidate format
    kb="$(dir_size_kb "$d")"; [[ "$kb" -gt 0 ]] || continue
    printf '%s\t%s\t%s\t%s\n' "$kb" "$d" ".next — ${d#"$BASE_DIR"/}" "auto"
  done < <(find "$BASE_DIR" \( -name .git -o -name node_modules \) -prune -o -type d -name .next -print0 2>/dev/null)

  # node_modules (top-level per project), tag by activity
  while IFS= read -r -d '' d; do
    [[ "$d" == *$'\n'* || "$d" == *$'\t'* ]] && continue
    kb="$(dir_size_kb "$d")"; [[ "$kb" -gt 0 ]] || continue
    proj="$(_dev_project_of "$d")"
    if [[ "$proj" == "$BASE_DIR" ]]; then
      # orphan node_modules directly under BASE_DIR — no project; never run the
      # (expensive, whole-tree) activity check on BASE_DIR. Safe to drop.
      printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/} (verwaist)" "auto"
    elif developer_project_inactive "$proj" "$INACTIVE_DAYS"; then
      printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/}" "auto"
    else
      printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/} (aktiv)" "manual"
    fi
  done < <(find "$BASE_DIR" -name .git -prune -o -type d -name node_modules -prune -print0 2>/dev/null)
}
# Note: pruning node_modules means find never descends into one, so nested
# (package-level) node_modules are never listed — only each project's top one.

developer_clean() { # path...
  local total=0 kb p
  for p in "$@"; do
    kb="$(dir_size_kb "$p")"
    if safe_rm "$p"; then total=$((total + kb)); fi
  done
  echo "$total"
}
```

- [ ] **Step 4: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS.

- [ ] **Step 5: Static check + commit**

```bash
shellcheck lib/cleaners/developer.sh tests/test_developer.sh
git add lib/cleaners/developer.sh tests/test_developer.sh
git commit -m "Add developer cleaner with active/inactive detection"
```

---

### Task 6: `lib/cleaners/pnpm.sh` — pnpm store prune

**Files:**
- Create: `lib/cleaners/pnpm.sh`, `tests/test_pnpm.sh`, `tests/stubs/pnpm`

**Interfaces:**
- Consumes: `dir_size_kb`.
- Produces: `PNPM_TITLE`, `PNPM_AUTO="yes"`; `pnpm_store_path` → echoes store dir (`pnpm store path`, fallback `$HOME/Library/pnpm/store`); `pnpm_scan` → one candidate (store size, flag `auto`) if pnpm present; `pnpm_clean <path>...` → runs `pnpm store prune`, prints freed KB (before−after).

- [ ] **Step 1: Create the pnpm stub `tests/stubs/pnpm`**

```bash
#!/usr/bin/env bash
# Test stub for pnpm. "store path" prints $PNPM_STUB_STORE; "store prune" shrinks it.
case "$1 $2" in
  "store path")  echo "$PNPM_STUB_STORE" ;;
  "store prune") rm -rf "$PNPM_STUB_STORE/orphan" 2>/dev/null; echo "pruned" ;;
  *) echo "stub: unknown $*" >&2; exit 1 ;;
esac
```

- [ ] **Step 2: Write the failing test `tests/test_pnpm.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"
source "$DIR/../lib/measure.sh"
source "$DIR/../lib/cleaners/pnpm.sh"

chmod +x "$DIR/stubs/pnpm"
export PATH="$DIR/stubs:$PATH"
export PNPM_STUB_STORE="$(mktempdir)/store"
mkdir -p "$PNPM_STUB_STORE/keep" "$PNPM_STUB_STORE/orphan"
printf 'x%.0s' {1..8192} > "$PNPM_STUB_STORE/orphan/big"

assert_eq "$(pnpm_store_path)" "$PNPM_STUB_STORE" "store path via pnpm"
assert_contains "$(pnpm_scan)" "$PNPM_STUB_STORE" "scan lists store"
freed="$(pnpm_clean "$PNPM_STUB_STORE")"
assert_success test "$freed" -ge 0
assert_fail test -d "$PNPM_STUB_STORE/orphan"   # prune removed orphan
rm -rf "$(dirname "$PNPM_STUB_STORE")"
cb_test_summary
```

- [ ] **Step 3: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`lib/cleaners/pnpm.sh` missing).

- [ ] **Step 4: Implement `lib/cleaners/pnpm.sh`**

```bash
#!/usr/bin/env bash
# Cleaner: pnpm store prune. SOURCE this file.
PNPM_TITLE="pnpm store (verwaiste Pakete)"
PNPM_AUTO="yes"

pnpm_store_path() {
  if command -v pnpm >/dev/null 2>&1; then
    pnpm store path 2>/dev/null || echo "$HOME/Library/pnpm/store"
  else
    echo "$HOME/Library/pnpm/store"
  fi
}

pnpm_scan() {
  command -v pnpm >/dev/null 2>&1 || return 0
  local store kb; store="$(pnpm_store_path)"
  [[ -d "$store" ]] || return 0
  kb="$(dir_size_kb "$store")"
  printf '%s\t%s\t%s\t%s\n' "$kb" "$store" "pnpm store prune" "auto"
}

pnpm_clean() { # path... (path is the store; prune is global)
  command -v pnpm >/dev/null 2>&1 || { echo 0; return 0; }
  local store before after; store="$(pnpm_store_path)"
  before="$(dir_size_kb "$store")"
  pnpm store prune >/dev/null 2>&1 || true
  after="$(dir_size_kb "$store")"
  echo $(( before > after ? before - after : 0 ))
}
```

- [ ] **Step 5: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS.

- [ ] **Step 6: Static check + commit**

```bash
shellcheck lib/cleaners/pnpm.sh tests/test_pnpm.sh tests/stubs/pnpm
git add lib/cleaners/pnpm.sh tests/test_pnpm.sh tests/stubs/pnpm
git commit -m "Add pnpm store cleaner"
```

---

### Task 7: `lib/cleaners/caches.sh` — system caches

**Files:**
- Create: `lib/cleaners/caches.sh`, `tests/test_caches.sh`

**Interfaces:**
- Consumes: `dir_size_kb`, `safe_rm`.
- Produces: `CACHES_TITLE`, `CACHES_AUTO="yes"`; `caches_paths` → prints the known cache dirs that exist (one per line); `caches_scan` → candidate per existing cache dir (flag `auto`); `caches_clean <path>...` → `safe_rm` each (only the contents-bearing cache dirs), prints freed KB.

Note: `brew cleanup -s` is intentionally **out of scope** (it's a command, not a guarded path under `CB_ALLOWED_ROOTS`, and usually frees little). YAGNI — not implemented in any task.

- [ ] **Step 1: Write the failing test `tests/test_caches.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"
source "$DIR/../lib/measure.sh"
source "$DIR/../lib/safety.sh"

fakehome="$(mktempdir)"
export HOME="$fakehome"
mkdir -p "$HOME/Library/Caches/ms-playwright/x" "$HOME/Library/Caches/trivy/y"
printf 'x%.0s' {1..4096} > "$HOME/Library/Caches/ms-playwright/x/f"
CB_ALLOWED_ROOTS=("$HOME/Library/Caches")
source "$DIR/../lib/cleaners/caches.sh"

assert_contains "$(caches_paths)" "ms-playwright" "lists playwright cache"
assert_contains "$(caches_scan)" "auto" "scan marks auto"
freed="$(caches_clean "$HOME/Library/Caches/ms-playwright")"
assert_fail test -d "$HOME/Library/Caches/ms-playwright"
assert_success test "$freed" -ge 4
rm -rf "$fakehome"
cb_test_summary
```

- [ ] **Step 2: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`lib/cleaners/caches.sh` missing).

- [ ] **Step 3: Implement `lib/cleaners/caches.sh`**

```bash
#!/usr/bin/env bash
# Cleaner: regenerable system caches. SOURCE this file.
CACHES_TITLE="System-Caches (playwright, trivy, Xcode DerivedData)"
CACHES_AUTO="yes"

caches_paths() {
  local p
  for p in \
    "$HOME/Library/Caches/ms-playwright" \
    "$HOME/Library/Caches/trivy" \
    "$HOME/Library/Developer/Xcode/DerivedData"; do
    [[ -d "$p" ]] && printf '%s\n' "$p"
  done
}

caches_scan() {
  local p kb
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    [[ "$p" == *$'\n'* || "$p" == *$'\t'* ]] && continue   # candidate format is TAB-delimited
    kb="$(dir_size_kb "$p")"; [[ "$kb" -gt 0 ]] || continue
    printf '%s\t%s\t%s\t%s\n' "$kb" "$p" "Cache — ${p#"$HOME"/}" "auto"
  done < <(caches_paths)
}

caches_clean() { # path...
  local total=0 kb p
  for p in "$@"; do
    kb="$(dir_size_kb "$p")"
    if safe_rm "$p"; then total=$((total + kb)); fi
  done
  echo "$total"
}
```

- [ ] **Step 4: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS.

- [ ] **Step 5: Static check + commit**

```bash
shellcheck lib/cleaners/caches.sh tests/test_caches.sh
git add lib/cleaners/caches.sh tests/test_caches.sh
git commit -m "Add system caches cleaner"
```

---

### Task 8: `lib/cleaners/docker.sh` — guarded Docker prune

**Files:**
- Create: `lib/cleaners/docker.sh`, `tests/test_docker.sh`, `tests/stubs/docker`

**Interfaces:**
- Consumes: nothing from other cleaners.
- Produces:
  - `DOCKER_TITLE`, `DOCKER_AUTO="no"` (never auto).
  - `run_with_timeout <secs> <cmd...>` → pure-Bash bounded run; returns 124 on timeout.
  - `docker_daemon_ready` → 0 if `docker info` returns within 5s, else 1.
  - `docker_reclaimable_kb` → KB Docker reports as reclaimable (`docker system df --format json`, summed), 0 if daemon down.
  - `docker_scan` → one candidate (reclaimable KB, flags `guarded,manual`) if daemon ready.
  - `docker_clean <path>...` → runs `docker system prune -af` **without `--volumes`**, prints reclaimed KB parsed from output (0 if daemon down). Refuses if any arg is `--volumes`.

- [ ] **Step 1: Create the docker stub `tests/stubs/docker`**

```bash
#!/usr/bin/env bash
# Test stub for docker. Behaviour controlled by DOCKER_STUB_MODE.
case "$DOCKER_STUB_MODE:$*" in
  down:*) exit 1 ;;
  *":info") echo "Server: ok" ;;
  *"system df --format json")
    echo '{"Type":"Images","Reclaimable":"1.5GB (50%)"}' ;;
  *"system df"*) echo "Images 1 0 1.5GB 1.5GB (100%)" ;;
  *"system prune"*)
    for a in "$@"; do [[ "$a" == "--volumes" ]] && { echo "stub: volumes must never be passed" >&2; exit 99; }; done
    echo "Total reclaimed space: 1.5GB" ;;
  *) echo "stub: unknown $*" >&2; exit 1 ;;
esac
```

- [ ] **Step 2: Write the failing test `tests/test_docker.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"
source "$DIR/../lib/cleaners/docker.sh"

chmod +x "$DIR/stubs/docker"
export PATH="$DIR/stubs:$PATH"

# run_with_timeout: 124 only on real timeout; real exit codes preserved otherwise
assert_eq "$(run_with_timeout 1 sleep 3; echo $?)" "124" "timeout fires"
assert_eq "$(run_with_timeout 2 true; echo $?)" "0" "fast success -> 0"
assert_eq "$(run_with_timeout 2 false; echo $?)" "1" "fast failure keeps exit code (not 124)"
# the internal killer kill/wait must not abort a caller under `set -e`
assert_eq "$( set -e; run_with_timeout 2 true && echo ok )" "ok" "no set -e crash from killer waits"

export DOCKER_STUB_MODE=up
assert_success docker_daemon_ready
assert_contains "$(docker_scan)" "guarded" "scan marks guarded"

# clean parses reclaimed space and never passes --volumes (stub exits 99 if it sees it)
freed="$(docker_clean)"
assert_eq "$freed" "1572864" "1.5GB reclaimed -> 1572864 KB (unit converted)"
assert_fail docker_clean --volumes            # explicit refusal

export DOCKER_STUB_MODE=down
assert_fail docker_daemon_ready
assert_eq "$(docker_clean)" "0" "daemon down -> 0 freed"
cb_test_summary
```

- [ ] **Step 3: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`lib/cleaners/docker.sh` missing).

- [ ] **Step 4: Implement `lib/cleaners/docker.sh`**

```bash
#!/usr/bin/env bash
# Cleaner: Docker prune (manual + guarded only). SOURCE this file.
export LC_NUMERIC=C   # docker_clean uses bc on decimal sizes (e.g. 1.5GB)
DOCKER_TITLE="Docker (system prune, ohne Volumes)"
DOCKER_AUTO="no"

run_with_timeout() { # secs cmd...   (no gtimeout on this machine)
  # Returns the command's real exit code; returns 124 ONLY on timeout.
  local secs="$1"; shift
  "$@" & local pid=$!
  ( sleep "$secs"; kill -TERM "$pid" 2>/dev/null ) & local killer=$!
  local rc=0
  wait "$pid" 2>/dev/null || rc=$?
  # NOTE: every kill/wait on the killer is `|| true`-guarded — a terminated
  # `wait` returns 143 which would abort callers running under `set -e`.
  if kill -0 "$killer" 2>/dev/null; then
    # killer still sleeping => command finished first => NOT a timeout.
    pkill -P "$killer" 2>/dev/null || true     # kill the child `sleep` FIRST (else it orphans to PID 1)
    kill -TERM "$killer" 2>/dev/null || true   # then the subshell itself
    wait "$killer" 2>/dev/null || true
    return "$rc"
  else
    # killer already exited => its sleep elapsed and it killed us => timeout.
    wait "$killer" 2>/dev/null || true
    return 124
  fi
}

docker_daemon_ready() {
  command -v docker >/dev/null 2>&1 || return 1
  run_with_timeout 5 docker info >/dev/null 2>&1
}

docker_reclaimable_kb() {
  docker_daemon_ready || { echo 0; return 0; }
  # Sum 'Reclaimable' values from JSON. Robust: rows without a parseable size
  # (e.g. "0B", "-", null) are skipped via `capture(...)?` rather than aborting.
  docker system df --format json 2>/dev/null | jq -rs '
    [ .[] | (.Reclaimable // "" | capture("(?<n>[0-9.]+)(?<u>[GMKkTt]?)B")?)
      | select(. != null)
      | (.n|tonumber) * (if (.u=="T" or .u=="t") then 1073741824 elif .u=="G" then 1048576 elif .u=="M" then 1024 elif (.u=="K" or .u=="k") then 1 else 0.001 end)
    ] | (add // 0) | floor' 2>/dev/null || echo 0
}

docker_scan() {
  docker_daemon_ready || return 0
  local kb; kb="$(docker_reclaimable_kb)"; [[ -n "$kb" ]] || kb=0
  printf '%s\t%s\t%s\t%s\n' "$kb" "docker://system" "$DOCKER_TITLE" "guarded,manual"
}

docker_clean() { # args... — must never include --volumes
  local a
  for a in "$@"; do [[ "$a" == "--volumes" ]] && { echo "docker_clean: --volumes is forbidden" >&2; return 1; }; done
  docker_daemon_ready || { echo 0; return 0; }
  local out line num unit
  out="$(docker system prune -af 2>/dev/null || true)"
  # Parse "Total reclaimed space: 1.5GB" — keep BOTH number and unit, -> KB.
  # Docker emits lowercase "kB" for kilobytes, so the unit class includes k/K.
  line="$(printf '%s\n' "$out" | sed -n 's/.*Total reclaimed space: *\([0-9.]*[KMGTkmgt]*B\).*/\1/p' | head -1)"
  [[ -n "$line" ]] || { echo 0; return 0; }
  num="$(printf '%s' "$line" | sed -n 's/^\([0-9.]*\).*/\1/p')"
  unit="$(printf '%s' "$line" | sed -n 's/^[0-9.]*\([KMGTkmgt]*\)B$/\1/p' | tr '[:lower:]' '[:upper:]')"
  local factor
  case "$unit" in
    G) factor=1048576 ;; M) factor=1024 ;; K) factor=1 ;; T) factor=1073741824 ;; *) factor=0 ;;  # plain B -> ~0 KB
  esac
  echo "$(echo "scale=0; ($num*$factor)/1" | bc)"
}
```

- [ ] **Step 5: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS.

- [ ] **Step 6: Static check + commit**

```bash
shellcheck lib/cleaners/docker.sh tests/test_docker.sh tests/stubs/docker
git add lib/cleaners/docker.sh tests/test_docker.sh tests/stubs/docker
git commit -m "Add guarded docker cleaner with pure-bash timeout"
```

---

### Task 9: `lib/ui.sh` — gum wrappers + notification

**Files:**
- Create: `lib/ui.sh`, `tests/test_ui.sh`

**Interfaces:**
- Consumes: `format_kb`, `free_space_gb`.
- Produces:
  - `ui_have_gum` → 0 if `gum` present.
  - `ui_header <free_gb> <threshold_gb>` → prints a bordered header string (uses `gum style` if present, plain box otherwise). Color: green if free≥threshold, red if below.
  - `ui_notify <title> <message>` → builds and runs an `osascript -e 'display notification ...'` command (no-op if `osascript` absent). `CB_NOTIFY_DRYRUN=1` makes it print the script instead of running it (for tests).
  - `ui_confirm <prompt>` / `ui_confirm_danger <prompt>` → 0/1 (gum confirm, or read -p fallback).

- [ ] **Step 1: Write the failing test `tests/test_ui.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"
source "$DIR/../lib/measure.sh"
source "$DIR/../lib/ui.sh"

assert_contains "$(ui_header 13 25)" "13" "header shows free gb"
out="$(CB_NOTIFY_DRYRUN=1 ui_notify "Cleanbuddy" "9 GB frei")"
assert_contains "$out" "display notification" "notify builds osascript"
assert_contains "$out" "9 GB frei" "notify carries message"
cb_test_summary
```

- [ ] **Step 2: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`lib/ui.sh` missing).

- [ ] **Step 3: Implement `lib/ui.sh`**

```bash
#!/usr/bin/env bash
# gum-based UI helpers + macOS notification. SOURCE this file.
ui_have_gum() { command -v gum >/dev/null 2>&1; }

ui_header() { # free_gb threshold_gb
  local free="$1" thr="$2" color=46 text
  [[ "$free" -lt "$thr" ]] && color=196
  text="🧹 Cleanbuddy   —   Frei: ${free} GB / Schwelle: ${thr} GB"
  if ui_have_gum; then
    gum style --border rounded --padding "0 2" --foreground "$color" "$text"
  else
    printf '== %s ==\n' "$text"
  fi
}

ui_notify() { # title message
  local title="$1" msg="$2" script
  script="display notification \"${msg//\"/\\\"}\" with title \"${title//\"/\\\"}\""
  if [[ "${CB_NOTIFY_DRYRUN:-0}" == "1" ]]; then printf '%s\n' "$script"; return 0; fi
  command -v osascript >/dev/null 2>&1 && osascript -e "$script" >/dev/null 2>&1 || true
}

ui_confirm() { # prompt
  if ui_have_gum; then gum confirm "$1"; else read -r -p "$1 [y/N] " a; [[ "$a" == y || "$a" == Y ]]; fi
}

ui_confirm_danger() { # prompt (extra emphasis)
  if ui_have_gum; then gum confirm --prompt.foreground 196 "⚠️  $1"; else read -r -p "⚠️  $1 [y/N] " a; [[ "$a" == y || "$a" == Y ]]; fi
}
```

- [ ] **Step 4: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS.

- [ ] **Step 5: Static check + commit**

```bash
shellcheck lib/ui.sh tests/test_ui.sh
git add lib/ui.sh tests/test_ui.sh
git commit -m "Add gum UI helpers and notification"
```

---

### Task 10: `cleanbuddy.sh` — orchestrator + cleaner registry

**Files:**
- Create: `cleanbuddy.sh`, `lib/core.sh`, `tests/test_core.sh`

**Interfaces:**
- Consumes: every module above.
- Produces (in `lib/core.sh`, so it is testable without the interactive entrypoint):
  - `CB_CLEANERS` (array of enabled cleaner names, e.g. `developer pnpm caches docker`) built from `ENABLE_*`.
  - `cb_scan_all` → concatenates every enabled cleaner's `<name>_scan`, prefixing each line with the cleaner name + TAB: `name \t kb \t path \t label \t flags`.
  - `cb_auto_candidates` → from `cb_scan_all`, keeps only lines whose cleaner has `AUTO=yes` **and** whose flags contain `auto`. Prints `name \t path` pairs.
  - `cb_run <name> <path>...` → dispatches to `<name>_clean`, echoes freed KB.
  - `cb_run_auto` → runs every cleaner over its `cb_auto_candidates` paths, echoes total freed KB.
- `cleanbuddy.sh` starts with the bash≥4 guard, then parses args: no args → full menu (Frühjahrsputz, Auswählen…, Nur scannen, Docker…, Verlauf, Einstellungen, Beenden — spec Section 4); `--scan` → scan tables; `--auto` → run auto set; `uninstall`/`--uninstall` → delegates to `install.sh --uninstall` (spec Section 8); `--help`. Docker is reachable only via the guarded `cmd_docker` (extra red confirm, never `--volumes`).

- [ ] **Step 1: Write the failing test `tests/test_core.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"

# Build an isolated env with two fake cleaners to exercise the registry generically.
export XDG_CONFIG_HOME="$(mktempdir)"
ROOT="$(cd "$DIR/.." && pwd)"
source "$ROOT/lib/measure.sh"; source "$ROOT/lib/safety.sh"
source "$ROOT/config.sh"; cb_load_config

# stub cleaners
ALPHA_AUTO="yes"; alpha_scan() { printf '10\t/a\tAlpha\tauto\n20\t/am\tAlphaManual\tmanual\n'; }
alpha_clean() { echo $(( $# * 5 )); }
BETA_AUTO="no";  beta_scan()  { printf '99\t/b\tBeta\tguarded,manual\n'; }
beta_clean()  { echo 0; }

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
```

- [ ] **Step 2: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`lib/core.sh` missing).

- [ ] **Step 3: Implement `lib/core.sh`**

```bash
#!/usr/bin/env bash
# Cleaner registry + orchestration logic (no TUI). SOURCE this file.

cb_build_registry() {
  CB_CLEANERS=()
  [[ "${ENABLE_DEVELOPER:-true}" == true ]] && CB_CLEANERS+=(developer)
  [[ "${ENABLE_PNPM:-true}"      == true ]] && CB_CLEANERS+=(pnpm)
  [[ "${ENABLE_CACHES:-true}"    == true ]] && CB_CLEANERS+=(caches)
  [[ "${ENABLE_DOCKER:-true}"    == true ]] && CB_CLEANERS+=(docker)
}

cb_scan_all() { # -> name \t kb \t path \t label \t flags
  local name line
  for name in "${CB_CLEANERS[@]}"; do
    while IFS= read -r line; do
      [[ -n "$line" ]] && printf '%s\t%s\n' "$name" "$line"
    done < <("${name}_scan")
  done
}

cb_auto_candidates() { # -> name \t path   (AUTO=yes cleaners, auto-flagged lines)
  local name kb path label flags auto_var auto_val
  while IFS=$'\t' read -r name kb path label flags; do
    auto_var="$(tr '[:lower:]' '[:upper:]' <<< "$name")_AUTO"
    auto_val=no
    [[ -v "$auto_var" ]] && auto_val="${!auto_var}"   # set-u-safe: only indirect-expand if set
    [[ "$auto_val" == yes ]] || continue
    [[ ",$flags," == *",auto,"* ]] || continue
    printf '%s\t%s\n' "$name" "$path"
  done < <(cb_scan_all)
}

cb_run() { # name path... -> freed KB
  local name="$1"; shift
  "${name}_clean" "$@"
}

cb_run_auto() { # -> total freed KB
  # No associative arrays (must run under bash 3.2 via launchd). Iterate cleaners
  # in registry order; for each AUTO=yes cleaner, collect its auto-flagged paths.
  local total=0 name auto_var auto_val title_var title kb path label flags
  for name in "${CB_CLEANERS[@]}"; do
    auto_var="$(tr '[:lower:]' '[:upper:]' <<< "$name")_AUTO"
    auto_val=no
    [[ -v "$auto_var" ]] && auto_val="${!auto_var}"   # set-u-safe
    [[ "$auto_val" == yes ]] || continue
    local -a paths=()
    while IFS=$'\t' read -r kb path label flags; do
      [[ ",$flags," == *",auto,"* ]] || continue
      paths+=("$path")
    done < <("${name}_scan")
    if [[ ${#paths[@]} -gt 0 ]]; then
      title_var="$(tr '[:lower:]' '[:upper:]' <<< "$name")_TITLE"
      title="$name"; [[ -v "$title_var" ]] && title="${!title_var}"
      printf '· %s …\n' "$title" >&2   # per-category progress (stderr; watcher logs it)
      total=$(( total + $(cb_run "$name" "${paths[@]}") ))
    fi
  done
  echo "$total"
}
```

- [ ] **Step 4: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS.

- [ ] **Step 5: Write `cleanbuddy.sh` (entrypoint)**

```bash
#!/usr/bin/env bash
set -euo pipefail
(( ${BASH_VERSINFO[0]:-0} >= 4 )) || { echo "Cleanbuddy braucht bash >= 4 (brew install bash)"; exit 1; }
# Resolve symlinks so the installed ~/.local/bin/cleanbuddy symlink still locates lib/.
_SRC="${BASH_SOURCE[0]}"
while [[ -L "$_SRC" ]]; do
  _D="$(cd -P "$(dirname "$_SRC")" && pwd)"; _SRC="$(readlink "$_SRC")"
  [[ "$_SRC" != /* ]] && _SRC="$_D/$_SRC"
done
ROOT="$(cd -P "$(dirname "$_SRC")" && pwd)"
source "$ROOT/lib/measure.sh"; source "$ROOT/lib/safety.sh"; source "$ROOT/lib/report.sh"
source "$ROOT/lib/ui.sh"; source "$ROOT/config.sh"
source "$ROOT/lib/cleaners/developer.sh"; source "$ROOT/lib/cleaners/pnpm.sh"
source "$ROOT/lib/cleaners/caches.sh"; source "$ROOT/lib/cleaners/docker.sh"
source "$ROOT/lib/core.sh"
cb_load_config; cb_build_registry

_title_of() { local v t; v="$(tr '[:lower:]' '[:upper:]' <<< "$1")_TITLE"; t="$1"; [[ -v "$v" ]] && t="${!v}"; printf '%s' "$t"; }

# Run a destructive command holding the shared lock so a manual run and the
# launchd watcher never clean concurrently (spec Section 6).
_run_locked() { # cmd...
  # with_lock returns 75 ONLY when it could not acquire the lock; any other
  # non-zero is the command's own failure (don't mislabel it as "busy").
  local rc=0
  with_lock "$CB_LOCK_FILE" "$@" || rc=$?
  [[ "$rc" -eq 75 ]] && echo "⏳ Es läuft bereits ein Putz (Wächter aktiv?) — bitte gleich erneut versuchen."
  return 0
}

cmd_scan() {
  ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
  local name
  for name in "${CB_CLEANERS[@]}"; do
    "${name}_scan" | render_candidates "$(_title_of "$name")" 10
    echo
  done
}

cmd_spring_clean() { # all AUTO-eligible: dry-run preview -> confirm -> clean -> before/after
  local before after freed preview est
  before="$(free_space_kb "$BASE_DIR")"
  ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
  # Dry-run preview: exactly the auto-eligible candidates (flag 'auto') + estimate.
  preview="$(cb_scan_all | awk -F'\t' '$5 ~ /(^|,)auto(,|$)/ {print $2"\t"$3"\t"$4"\t"$5}')"
  if [[ -z "$preview" ]]; then echo "Nichts Sicheres zu putzen 🎉"; return 0; fi
  printf '%s\n' "$preview" | render_candidates "Vorschau — wird geputzt" 15
  est="$(printf '%s\n' "$preview" | sum_kb)"
  printf '\nGeschätzter Gewinn: %s\n\n' "$(format_kb "$est")"
  ui_confirm "Frühjahrsputz starten?" || { echo "Abgebrochen."; return 0; }
  freed="$(cb_run_auto)"      # prints per-category progress to stderr while running
  after="$(free_space_kb "$BASE_DIR")"
  cb_history_append "manual" "$freed" "$before" "$after"
  printf '✅ %s frei gemacht. Frei: %s → %s\n' "$(format_kb "$freed")" "$(format_kb "$before")" "$(format_kb "$after")"
}

cmd_select() { # interactive multi-select over all non-docker candidates
  ui_have_gum || { echo "Auswählen braucht gum."; return 0; }
  local lines chosen name path freed=0 before after idx row
  lines="$(cb_scan_all | grep -v $'\tdocker://' || true)"   # || true: empty scan must not trip set -e
  [[ -n "$lines" ]] || { echo "Nichts zu putzen."; return 0; }
  before="$(free_space_kb "$BASE_DIR")"
  # show "index  size  label"; map the chosen index back to name+path
  chosen="$(printf '%s\n' "$lines" | awk -F'\t' '{printf "%s\t%s  %s\n",NR,$2,$4}' \
    | gum choose --no-limit --header "Auswählen (Space) — Enter putzt" | cut -f1 || true)"
  [[ -n "$chosen" ]] || { echo "Nichts gewählt."; return 0; }
  while IFS= read -r idx; do
    [[ -n "$idx" ]] || continue
    row="$(printf '%s\n' "$lines" | sed -n "${idx}p")"
    name="$(printf '%s' "$row" | cut -f1)"; path="$(printf '%s' "$row" | cut -f3)"
    freed=$(( freed + $(cb_run "$name" "$path") ))
  done <<< "$chosen"
  after="$(free_space_kb "$BASE_DIR")"
  cb_history_append "manual" "$freed" "$before" "$after"
  printf '✅ %s frei gemacht.\n' "$(format_kb "$freed")"
}

cmd_docker() { # guarded: never auto, extra red confirm, no --volumes
  docker_daemon_ready || { echo "Docker-Daemon nicht erreichbar — bitte Docker Desktop starten."; return 0; }
  docker_scan | render_candidates "Docker" 5; echo
  ui_confirm_danger "docker system prune -af (ohne --volumes, Volumes/DB bleiben) ausführen?" || { echo "Abgebrochen."; return 0; }
  local freed; freed="$(docker_clean)"
  printf '✅ Docker: %s zurückgewonnen.\n' "$(format_kb "$freed")"
  echo "Hinweis: Docker.raw schrumpft erst über Docker Desktop → Settings → Troubleshoot → Purge."
}

cmd_history() {
  [[ -f "$CB_HISTORY_FILE" ]] || { echo "Noch kein Verlauf."; return 0; }
  echo "Zeit                 Modus  Frei gemacht"
  awk -F'\t' '{printf "%s  %-5s  %s KB\n",$1,$2,$3}' "$CB_HISTORY_FILE" | tail -20
}

cmd_auto() { cb_run_auto >/dev/null; }   # CLI --auto: run the auto set, discard the KB total

cmd_settings() {
  echo "Config: $CB_CONFIG_FILE"
  printf 'THRESHOLD_GB=%s  INACTIVE_DAYS=%s  WATCH_HOUR=%s\n' "$THRESHOLD_GB" "$INACTIVE_DAYS" "$WATCH_HOUR"
  printf 'BASE_DIR=%s\n' "$BASE_DIR"
  printf 'ENABLE: developer=%s pnpm=%s caches=%s docker=%s\n' \
    "$ENABLE_DEVELOPER" "$ENABLE_PNPM" "$ENABLE_CACHES" "$ENABLE_DOCKER"
  echo "(Werte in $CB_CONFIG_FILE bearbeiten.)"
}

main_menu() {
  ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
  [[ -n "$(cb_history_last)" ]] && printf 'Letzter Putz: %s\n' "$(cb_history_last_human)"
  local choice
  if ui_have_gum; then
    choice="$(gum choose \
      "Frühjahrsputz (alles Sichere)" "Auswählen…" "Nur scannen" \
      "Docker…" "Verlauf" "Einstellungen" "Beenden")"
  else
    echo "1) Frühjahrsputz 2) Auswählen 3) Scannen 4) Docker 5) Verlauf 6) Einstellungen 7) Beenden"
    read -r choice
  fi
  case "$choice" in
    "Frühjahrsputz"*|1) _run_locked cmd_spring_clean ;;   # destructive -> locked
    "Auswählen"*|2) _run_locked cmd_select ;;             # destructive -> locked
    "Nur scannen"|3) cmd_scan ;;                            # read-only
    "Docker"*|4) _run_locked cmd_docker ;;                # destructive -> locked
    "Verlauf"|5) cmd_history ;;                             # read-only
    "Einstellungen"|6) cmd_settings ;;                     # read-only
    *) echo "Tschüss 🧹" ;;
  esac
}

case "${1:-}" in
  --scan) cmd_scan ;;                                       # read-only, no lock
  --auto) _run_locked cmd_auto; echo "auto done" ;;
  uninstall|--uninstall) bash "$ROOT/install.sh" --uninstall ;;
  -h|--help) echo "Usage: cleanbuddy [--scan|--auto|uninstall|--help]"; echo "(keine Args = interaktives Menü)";;
  "") main_menu ;;
  *) echo "Unknown option: $1" >&2; exit 1 ;;
esac
```

- [ ] **Step 6: Smoke-test the entrypoint (non-interactive)**

Run: `chmod +x cleanbuddy.sh && BASE_DIR="$PWD" ./cleanbuddy.sh --scan | head -5`
Expected: prints the header and at least one category table, no errors.

- [ ] **Step 7: Static check + commit**

```bash
shellcheck cleanbuddy.sh lib/core.sh tests/test_core.sh
bash tests/run.sh
git add cleanbuddy.sh lib/core.sh tests/test_core.sh
git commit -m "Add orchestrator, cleaner registry, and entrypoint"
```

---

### Task 11: `cleanbuddy-watch.sh` — threshold-gated auto cleanup

**Files:**
- Create: `cleanbuddy-watch.sh`, `lib/watch.sh`, `tests/test_watch.sh`

**Interfaces:**
- Consumes: `free_space_gb`, `free_space_kb`, `cb_run_auto`, `cb_history_append`, `ui_notify`, `with_lock`.
- Produces (in `lib/watch.sh`):
  - `cb_watch_should_run <free_gb> <threshold_gb>` → 0 if `free_gb < threshold_gb`.
  - `cb_watch_run` → if should-run: hold lock, run `cb_run_auto`, append history (`mode=auto`), notify; else append a `mode=skip` history line and exit 0.

- [ ] **Step 1: Write the failing test `tests/test_watch.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"
ROOT="$(cd "$DIR/.." && pwd)"
export XDG_CONFIG_HOME="$(mktempdir)"
source "$ROOT/lib/measure.sh"; source "$ROOT/lib/safety.sh"; source "$ROOT/lib/ui.sh"
source "$ROOT/config.sh"; cb_load_config
source "$ROOT/lib/watch.sh"

assert_success cb_watch_should_run 10 25     # below threshold -> run
assert_fail    cb_watch_should_run 40 25     # above -> skip

# stub the heavy bits so we can drive cb_watch_run deterministically
free_space_gb() { echo 10; }
free_space_kb() { echo 1000; }
cb_run_auto()   { echo 500; }
export CB_NOTIFY_DRYRUN=1
out="$(cb_watch_run)"
assert_contains "$out" "display notification" "watch notifies on run"
assert_contains "$(cb_history_last)" "auto" "watch logs auto run"
rm -rf "$XDG_CONFIG_HOME"
cb_test_summary
```

- [ ] **Step 2: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`lib/watch.sh` missing).

- [ ] **Step 3: Implement `lib/watch.sh`**

```bash
#!/usr/bin/env bash
# Watcher logic (no scheduling). SOURCE this file.
cb_watch_should_run() { # free_gb threshold_gb
  [[ "$1" -lt "$2" ]]
}

cb_watch_run() {
  local free_gb before after freed
  free_gb="$(free_space_gb "$BASE_DIR")"
  if ! cb_watch_should_run "$free_gb" "$THRESHOLD_GB"; then
    cb_history_append "skip" 0 "$(free_space_kb "$BASE_DIR")" "$(free_space_kb "$BASE_DIR")"
    return 0
  fi
  before="$(free_space_kb "$BASE_DIR")"
  freed="$(cb_run_auto)"
  after="$(free_space_kb "$BASE_DIR")"
  cb_history_append "auto" "$freed" "$before" "$after"
  local free_after_gb; free_after_gb="$(free_space_gb "$BASE_DIR")"   # POST-cleanup value
  ui_notify "🧹 Cleanbuddy" "Frühjahrsputz: $(format_kb "$freed") frei gemacht, jetzt ${free_after_gb} GB frei."
}
```

- [ ] **Step 4: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS.

- [ ] **Step 5: Write `cleanbuddy-watch.sh` (entrypoint)**

```bash
#!/usr/bin/env bash
set -euo pipefail
(( ${BASH_VERSINFO[0]:-0} >= 4 )) || { echo "Cleanbuddy braucht bash >= 4 (brew install bash)"; exit 1; }
# Resolve symlinks so the installed ~/.local/bin/cleanbuddy symlink still locates lib/.
_SRC="${BASH_SOURCE[0]}"
while [[ -L "$_SRC" ]]; do
  _D="$(cd -P "$(dirname "$_SRC")" && pwd)"; _SRC="$(readlink "$_SRC")"
  [[ "$_SRC" != /* ]] && _SRC="$_D/$_SRC"
done
ROOT="$(cd -P "$(dirname "$_SRC")" && pwd)"
source "$ROOT/lib/measure.sh"; source "$ROOT/lib/safety.sh"; source "$ROOT/lib/report.sh"
source "$ROOT/lib/ui.sh"; source "$ROOT/config.sh"
source "$ROOT/lib/cleaners/developer.sh"; source "$ROOT/lib/cleaners/pnpm.sh"
source "$ROOT/lib/cleaners/caches.sh"; source "$ROOT/lib/cleaners/docker.sh"
source "$ROOT/lib/core.sh"; source "$ROOT/lib/watch.sh"
cb_load_config; cb_build_registry
# Treat a busy lock (75) as a clean skip; propagate any REAL failure so it lands
# in the launchd StandardErrorPath log instead of being silently swallowed.
rc=0; with_lock "$CB_LOCK_FILE" cb_watch_run || rc=$?
[[ "$rc" -eq 75 ]] && exit 0
exit "$rc"
```

- [ ] **Step 6: Smoke-test (forced run via low threshold, dry notify)**

Run: `XDG_CONFIG_HOME="$(mktemp -d)" CB_NOTIFY_DRYRUN=1 THRESHOLD_GB=99999 bash -c 'source ./config.sh; cb_load_config; echo ok'`
Expected: prints `ok` (sanity that sourcing chain works). Full run is covered by unit tests.

- [ ] **Step 7: Static check + commit**

```bash
shellcheck cleanbuddy-watch.sh lib/watch.sh tests/test_watch.sh
bash tests/run.sh
git add cleanbuddy-watch.sh lib/watch.sh tests/test_watch.sh
git commit -m "Add threshold-gated watcher"
```

---

### Task 12: `install.sh` + launchd plist

**Files:**
- Create: `install.sh`, `tests/test_install.sh`

**Interfaces:**
- Produces:
  - `cb_render_plist <label> <bash_path> <watch_script> <hour>` → prints a valid LaunchAgent plist XML to stdout (interpreter = the passed bash path, never `/bin/bash`).
  - `_resolve_bash` → prints the path of a bash ≥ 4 (prefers `/opt/homebrew/bin/bash`, then `/usr/local/bin/bash`, then `command -v bash`), or returns non-zero if none qualifies.
  - `install.sh` (no args) → symlinks `cleanbuddy` + `cleanbuddy-watch` into `~/.local/bin`, renders the plist with `_resolve_bash` (errors out if no bash ≥ 4) to `~/Library/LaunchAgents/com.codevena.cleanbuddy.watch.plist`, `chmod 644` it, `launchctl unload -w` (ignore error) then `launchctl load -w`, and warns if `~/.local/bin` is not on PATH.
  - `install.sh --uninstall` → `launchctl unload`, removes the plist and symlinks (leaves config/history).
  - `install.sh --print-plist` → prints the rendered plist (used by the test; no side effects).

- [ ] **Step 1: Write the failing test `tests/test_install.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"
ROOT="$(cd "$DIR/.." && pwd)"
source "$ROOT/install.sh" --source-only   # defines functions, runs nothing

plist="$(cb_render_plist com.codevena.cleanbuddy.watch /opt/homebrew/bin/bash /tmp/cleanbuddy-watch.sh 13)"
assert_contains "$plist" "com.codevena.cleanbuddy.watch" "label present"
assert_contains "$plist" "<integer>13</integer>" "hour present"
assert_contains "$plist" "StartCalendarInterval" "scheduled"
assert_contains "$plist" "/tmp/cleanbuddy-watch.sh" "program path present"
assert_contains "$plist" "/opt/homebrew/bin/bash" "uses homebrew bash interpreter"
assert_fail grep -q "<string>/bin/bash</string>" <<< "$plist"   # never the 3.2 system bash
assert_contains "$plist" "EnvironmentVariables" "sets PATH for launchd"
assert_contains "$plist" "/opt/homebrew/bin:" "PATH includes Homebrew (finds docker/pnpm/jq)"
cb_test_summary
```

- [ ] **Step 2: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`install.sh` missing).

- [ ] **Step 3: Implement `install.sh`**

```bash
#!/usr/bin/env bash
set -euo pipefail
# Resolve symlinks so the installed ~/.local/bin/cleanbuddy symlink still locates lib/.
_SRC="${BASH_SOURCE[0]}"
while [[ -L "$_SRC" ]]; do
  _D="$(cd -P "$(dirname "$_SRC")" && pwd)"; _SRC="$(readlink "$_SRC")"
  [[ "$_SRC" != /* ]] && _SRC="$_D/$_SRC"
done
ROOT="$(cd -P "$(dirname "$_SRC")" && pwd)"
LABEL="com.codevena.cleanbuddy.watch"
BIN_DIR="$HOME/.local/bin"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

# Pick a bash >= 4 explicitly. `command -v bash` alone can resolve to /bin/bash
# (3.2) depending on the caller's PATH, which would fail the entrypoint guard.
_resolve_bash() {
  local b
  for b in /opt/homebrew/bin/bash /usr/local/bin/bash "$(command -v bash 2>/dev/null)"; do
    [[ -x "$b" ]] || continue
    if "$b" -c '(( ${BASH_VERSINFO[0]:-0} >= 4 ))' 2>/dev/null; then echo "$b"; return 0; fi
  done
  return 1
}

cb_render_plist() { # label bash_path watch_script hour
  cat <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$1</string>
  <key>ProgramArguments</key>
  <array><string>$2</string><string>$3</string></array>
  <key>StartCalendarInterval</key>
  <dict><key>Hour</key><integer>$4</integer><key>Minute</key><integer>0</integer></dict>
  <key>EnvironmentVariables</key>
  <dict><key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:$HOME/Library/pnpm:/usr/bin:/bin:/usr/sbin:/sbin</string></dict>
  <key>StandardOutPath</key><string>$HOME/.config/cleanbuddy/watch.out.log</string>
  <key>StandardErrorPath</key><string>$HOME/.config/cleanbuddy/watch.err.log</string>
</dict>
</plist>
XML
}

cb_install() {
  source "$ROOT/config.sh"; cb_load_config
  local bash_bin
  bash_bin="$(_resolve_bash)" || { echo "Kein bash >= 4 gefunden — bitte 'brew install bash'."; exit 1; }
  mkdir -p "$BIN_DIR" "$(dirname "$PLIST")"
  chmod +x "$ROOT/cleanbuddy.sh" "$ROOT/cleanbuddy-watch.sh"   # symlinks need the targets executable
  ln -sf "$ROOT/cleanbuddy.sh" "$BIN_DIR/cleanbuddy"
  ln -sf "$ROOT/cleanbuddy-watch.sh" "$BIN_DIR/cleanbuddy-watch"
  cb_render_plist "$LABEL" "$bash_bin" "$ROOT/cleanbuddy-watch.sh" "$WATCH_HOUR" > "$PLIST"
  chmod 644 "$PLIST"                                # launchd refuses group/world-writable plists
  launchctl unload -w "$PLIST" 2>/dev/null || true
  launchctl load -w "$PLIST"
  echo "Installiert. Wächter läuft täglich um ${WATCH_HOUR}:00 Uhr (Interpreter: $bash_bin)."
  case ":$PATH:" in *":$BIN_DIR:"*) : ;; *) echo "Hinweis: $BIN_DIR ist nicht im PATH — füge es in ~/.zshrc hinzu." ;; esac
}

cb_uninstall() {
  launchctl unload -w "$PLIST" 2>/dev/null || true
  rm -f "$PLIST" "$BIN_DIR/cleanbuddy" "$BIN_DIR/cleanbuddy-watch"
  echo "Deinstalliert (Config/History bleiben erhalten)."
}

case "${1:-}" in
  --source-only) : ;;                 # tests source the file without side effects
  --print-plist) source "$ROOT/config.sh"; cb_load_config; cb_render_plist "$LABEL" "$(_resolve_bash || command -v bash)" "$ROOT/cleanbuddy-watch.sh" "$WATCH_HOUR" ;;
  --uninstall) cb_uninstall ;;
  "") cb_install ;;
  *) echo "Usage: install.sh [--uninstall|--print-plist]"; exit 1 ;;
esac
```

- [ ] **Step 4: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS.

- [ ] **Step 5: Static check + commit**

```bash
shellcheck install.sh tests/test_install.sh
git add install.sh tests/test_install.sh
git commit -m "Add installer and launchd plist rendering"
```

---

### Task 13: Retire `cleanup.sh`, add README, full lint pass

**Files:**
- Create: `README.md`
- Delete: `~/Developer/cleanup.sh` (superseded; logic now lives in `lib/`)

**Interfaces:** none new.

- [ ] **Step 1: Write `README.md`**

````markdown
# 🧹 Cleanbuddy

Schickes Bash-Aufräum-Tool für den Mac: gum-TUI für manuelles Putzen plus
launchd-Wächter für den automatischen „Frühjahrsputz". Löscht nur Wegwerf-Daten
(`.next`, inaktive `node_modules`, `pnpm`-Store, System-Caches, Docker-Prune) —
nie Quellcode, Git, `.env` oder Docker-Volumes.

## Nutzung
```bash
./cleanbuddy.sh            # interaktives Menü
./cleanbuddy.sh --scan     # nur anzeigen, was Platz frisst
./cleanbuddy.sh --auto     # sichere Kategorien still aufräumen
./install.sh               # bin-Symlink + täglicher Wächter (launchd)
./install.sh --uninstall   # Wächter entfernen
```

## Sicherheit
- Größen via `du` (echte Blöcke), nie `ls` (Sparse-Dateien wie `Docker.raw`).
- Löschen nur über `safe_rm` (Allowlist von Wurzelpfaden, kein `..`, nie eine Wurzel selbst).
- Docker: nur manuell, `prune` **ohne** `--volumes`. `Docker.raw` schrumpfen:
  Docker Desktop → Settings → Troubleshoot → Clean/Purge data.

## Tests
```bash
bash tests/run.sh          # pure-Bash Harness, keine Abhängigkeiten
```

## Konfiguration
`~/.config/cleanbuddy/config` — `THRESHOLD_GB`, `INACTIVE_DAYS`, `BASE_DIR`,
`WATCH_HOUR`, `ENABLE_*`.
````

- [ ] **Step 2: Remove the superseded script**

```bash
rm -f "$HOME/Developer/cleanup.sh"
```

- [ ] **Step 3: Full static + test sweep**

Run:
```bash
shellcheck cleanbuddy.sh cleanbuddy-watch.sh install.sh config.sh lib/*.sh lib/cleaners/*.sh
bash tests/run.sh
```
Expected: shellcheck clean, `ALL PASS`.

- [ ] **Step 4: Commit**

```bash
git add README.md
git commit -m "Add README and retire legacy cleanup.sh"
```

---

## Self-Review

**1. Spec coverage:**
- gum-TUI → Tasks 9, 10. ✓
- 4 Bereiche (.next/node_modules, pnpm, caches, docker) → Tasks 5, 6, 7, 8. ✓
- du-not-ls → measure.sh (Task 1) + Global Constraints. ✓
- Auto-Putz, schwellwertbasiert, täglich, Notification → Tasks 11, 12. ✓
- Docker nie auto, prune ohne --volumes, Daemon-Check ohne timeout → Task 8 + Global Constraints. ✓
- Inaktiv-Erkennung (git/mtime, 30 Tage) → Task 5. ✓
- safe_rm Allowlist/Guards, Lock → Task 2. ✓
- Config + history.log → Task 3. ✓
- Install/launchd `com.codevena.cleanbuddy.watch` → Task 12. ✓
- cleanup.sh ersetzt → Task 13. ✓
- Tests via schlankem Harness (kein bats) → Task 1 + every task. ✓

**2. Placeholder scan:** No TBD/TODO/"handle edge cases"; every code step carries real code. ✓

**3. Type consistency:** Candidate format `kb\tpath\tlabel\tflags` used identically across cleaners, report, core. Cleaner contract `<name>_scan`/`<name>_clean` + `<NAME>_TITLE`/`<NAME>_AUTO` consistent. `cb_*` orchestration names consistent between core/watch/install. `free_space_kb`/`free_space_gb`/`format_kb`/`dir_size_kb`/`safe_rm`/`with_lock` referenced with the signatures defined in Tasks 1–2. ✓

## Plan-Gate Round 1 (Gemini via `agy`) — findings addressed

- **[CRITICAL] bash 3.2 / `declare -A` + `/bin/bash` plist** → removed the only associative array (`cb_run_auto` rewritten with parallel arrays); entrypoints guard `BASH_VERSINFO≥4`; plist renders the `command -v bash` interpreter (Homebrew 5.x), never `/bin/bash`. Verified: `/bin/bash`=3.2.57, `env bash`=5.3.12. (Global Constraints, Tasks 10, 11, 12)
- **[CRITICAL] `safe_rm` trailing-slash bypass** → trailing slashes stripped from path and roots before equality check. (Task 2)
- **[CRITICAL] inactive detection misses uncommitted work** → now `max(commit_ct, newest source mtime)`; inactive only if all signals old. New test: old commit + fresh file → active. (Task 5)
- **[CRITICAL] `docker_clean` ignored unit** → parses number AND unit (K/M/G/T) → KB. (Task 8)
- **[CRITICAL] `with_lock` RETURN-trap release** → rewritten: explicit release after run + stale-lock (dead-PID) recovery; returns the command's exit code. (Task 2)
- **[CRITICAL] `run_with_timeout` masked exit codes / leaked sleep** → returns real exit code, 124 only on real timeout, kills the sleeper via `pkill -P`. New test: fast failure keeps exit 1. (Task 8)
- **[WARN] menu omitted spec items / uninstall** → full menu (Auswählen/Docker/Verlauf/Einstellungen) + `cleanbuddy uninstall`. (Task 10)
- **[WARN] paths with spaces/newlines** → `find -print0` + `read -r -d ''`; newline-containing paths skipped. (Global Constraints, Task 5)
- **[WARN] `safe_rm` symlink escape** → symlinks refused outright. (Task 2)
- **[WARN] jq aborts on non-matching `Reclaimable`** → `capture(...)?` + `select`/`// 0`. (Task 8)
- **[WARN] weak lock test** → test now verifies a held lock blocks and a stale lock is recovered. (Task 2)
- **[WARN] `bar` used `seq`** → pure-bash loop. (Task 4)
- **[WARN] config sourcing = code execution** → refuse to source a group/world-writable config. (Task 3)
- **[INFO] launchctl load/unload, plist perms** → added `-w` and `chmod 644`. (Task 12)

## Plan-Gate Round 2 (Gemini via `agy`) — findings addressed

- **[CRITICAL] `safe_rm` parent-symlink escape** → resolves the whole path via `cd … && pwd -P` and re-checks against resolved roots; new parent-symlink test. (Task 2)
- **[CRITICAL] `run_with_timeout` killer `wait` aborts under `set -e`** → all killer `kill`/`wait` are `|| true`-guarded; new `set -e` no-crash test. (Task 8)
- **[CRITICAL] tests not under `set -e` masked the crash** → added a `( set -e; … )` regression test for run_with_timeout. (Task 8)
- **[CRITICAL] plist lacks PATH → launchd can't find docker/pnpm** → plist now sets `EnvironmentVariables → PATH` (Homebrew + pnpm + system); test asserts it. (Task 12)
- **[CRITICAL] manual mode skipped the lock** → manual destructive commands run through `_run_locked` (with_lock on `CB_LOCK_FILE`); same lock as the watcher. (Task 10)
- **[WARN] watcher notified with pre-cleanup free space** → recomputes free GB after cleanup. (Task 11)
- **[WARN] `with_lock` deadlock on crash before pid write** → empty/missing pidfile now treated as stale; new crash-lock test. (Task 2)
- **[WARN] node_modules directly under BASE_DIR ran activity check on the whole tree** → orphan node_modules detected and marked auto without the whole-tree scan. (Task 5)
- **[INFO] menu showed raw timestamp** → `cb_history_last_human` shows `vor N Tagen, X frei gemacht`. (Tasks 3, 10)
- **[INFO] config sourced without ownership check** → added `[[ -O ]]` owner check before sourcing. (Task 3)
- **[INFO] paths with literal TAB** → skipped in all scanners. (Tasks 5, 7)

## Plan-Gate Round 3 (Gemini via `agy`) — findings addressed

- **[CRITICAL] `with_lock` empty-pid recovery introduced a TOCTOU race** → empty pidfile is only stale once the lock is older than `STALE_SECS` (1h); a young empty lock blocks. New tests for old-empty (recover) and young-empty (block). (Task 2)
- **[CRITICAL] `safe_rm` refused deleting a path == an allowed root → Xcode DerivedData uncleanable** → Xcode allow-root is now the PARENT (`…/Developer/Xcode`), so DerivedData is a deletable child. (Task 3)
- **[WARN] Frühjahrsputz lacked dry-run preview / progress** → `cmd_spring_clean` shows a preview + estimated gain before confirm; `cb_run_auto` prints per-category progress. Spec reworded (in-process cleaners → progress lines, not `gum spin`). (Tasks 3-spec, 10)
- **[WARN] brew cleanup promised but unimplemented** → dropped from scope (YAGNI); removed from spec and Task 7 note. (spec, Task 7)
- **[WARN] `run_with_timeout` killed subshell before its child sleep → orphan** → `pkill -P` the child FIRST, then kill the subshell. (Task 8)
- **[WARN] docker size regex missed lowercase `kB`** → unit class now `[KMGTkmgt]`, normalized via `tr`; jq capture includes `k`. (Task 8)
- **[WARN] `find` didn't prune node_modules/.git → scanned inside every package** → `-prune` on `.git`/`node_modules`; large speedup. (Task 5)
- **[WARN] `command -v bash` could resolve to /bin/bash (3.2)** → `_resolve_bash` prefers `/opt/homebrew/bin/bash`, verifies `BASH_VERSINFO≥4`, errors otherwise. (Task 12)
- **[WARN] `free_space_gb` arithmetic error on empty df** → numeric guard; `free_space_kb`/`dir_size_kb` always emit a number and exit 0 (du/df perm-denied tolerated under `set -e`). (Task 1)
- **[INFO] weak docker freed assertion** → test now asserts `1.5GB → 1572864 KB`. (Task 8)
- **[INFO/REJECTED] "format_kb prints 1024M for 1048576"** → REJECTED: the code uses `-ge` (not `-gt`); verified `format_kb 1048576 = 1.0G` under the `LC_NUMERIC=C` that measure.sh exports. The reviewer misread the operator. (Task 1)

## Plan-Gate Round 4 (Gemini via `agy`) — findings addressed

- **[CRITICAL/REJECTED] "`${!var:-default}` is invalid Bash / bad substitution"** → REJECTED: verified valid in BOTH bash 5.3 and 3.2 (`${!auto_var:-no}` returns the indirect value or the default). The reviewer is mistaken; no change. (Task 10)
- **[WARN] trailing slash on BASE_DIR breaks the orphan check** → `cb_load_config` now strips trailing slashes from BASE_DIR. (Task 3)
- **[WARN] `_run_locked` mislabels a command failure as "busy"** → `with_lock` returns a distinct `75` on lock-acquire failure; `_run_locked` only prints "busy" for `75`. (Tasks 2, 10)
- **[INFO] install didn't ensure entrypoints executable** → `cb_install` runs `chmod +x` on both entrypoints before symlinking. (Task 12)

## Plan-Gate Round 5 (Gemini via `agy`) — findings addressed

- **[CRITICAL] `ROOT` didn't resolve symlinks → installed `~/.local/bin/cleanbuddy` symlink couldn't find `lib/`** → both entrypoints now resolve `BASH_SOURCE` through symlinks (BSD `readlink` loop) before computing `ROOT`. Verified the idiom on macOS (direct + via-symlink both locate `lib/`). (Tasks 10, 11)
- **[WARN] watcher `|| true` swallowed real errors** → now captures rc: busy (75) → clean `exit 0`; any other non-zero propagates to the launchd error log. (Task 11)
- **[INFO/REJECTED] "tests should use `set -e`"** → REJECTED: a test harness deliberately runs expected-failure commands (`assert_fail`); blanket `set -e` would abort on the first asserted failure. The specific `set -e` regression (run_with_timeout) is already covered by a scoped `( set -e; … )` subshell test. (Task 8)

## Plan-Gate Round 6 (Gemini via `agy`) — findings addressed

- **[CRITICAL] `developer_project_inactive` file-mtime pipeline could fail under `set -e`** → `head -1` closes the pipe early (SIGPIPE upstream) and BSD `xargs` runs `stat` once with no input; both make the pipeline non-zero under pipefail. Added `|| true` + a numeric guard. (Task 5)
- **[WARN] `tests/test_safety.sh` `rmdir` failed on a lock dir containing a pidfile** → use `rm -rf`. (Task 2)
- **[WARN] `docker_reclaimable_kb` jq didn't handle TB** → added `T/t` to the capture and conversion (parity with `docker_clean`). (Task 8)
- **[WARN] `docker.sh` used `bc` without `LC_NUMERIC=C`** → exported at the top of the file (Global-Constraints compliance). (Task 8)

## Plan-Gate Round 7 (Gemini via `agy`) — findings addressed

- **[CRITICAL ×2 / verified-false but reworked] "`${!var:-default}` is a bad substitution"** → The construct is valid in bash 3.2 and 5.x (re-verified). The reviewer repeated this false claim, so to remove the sticking point the code was rewritten to the unambiguous, `set -u`-safe two-step form: `val=no; [[ -v "$var" ]] && val="${!var}"` (in `cb_auto_candidates`, `cb_run_auto`, and `_title_of`). Same behavior, no combined `${!…:-…}`. Verified under `set -euo pipefail` that an unset `*_AUTO` does not crash. (Tasks 10)

## Plan-Gate Round 8 (Gemini via `agy`) — **VERDICT: PASS** ✅

Zero CRITICAL, zero WARN. One advisory INFO (test_config.sh umask sensitivity) — fixed by `chmod 600` on the test's config fixture for determinism. The plan-gate is satisfied; implementation may begin.
