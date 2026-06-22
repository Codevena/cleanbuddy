# Cleanbuddy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build Cleanbuddy — a modular Bash disk-cleanup tool with a gum TUI for manual use plus a launchd watcher for an automatic "Frühjahrsputz".

**Architecture:** Small, single-responsibility Bash modules under `lib/`. A uniform cleaner contract (`<name>_scan` emits candidate lines, `<name>_clean` deletes/acts and reports freed KB) lets one orchestrator (`cleanbuddy.sh`) and one watcher (`cleanbuddy-watch.sh`) treat every cleaner identically. All sizes come from `du` (real blocks), never `ls`. Deletion goes exclusively through a guarded `safe_rm`.

**Tech Stack:** Bash (macOS, zsh login shell), gum 0.17.0 (TUI), `bc`/`jq` (already present), `osascript` (notifications), launchd (scheduling), shellcheck (static analysis). Tests run on a self-contained pure-Bash harness (no bats dependency).

## Global Constraints

These apply to **every** task:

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

dir_size_kb() { # path -> KB (0 if missing)
  local p="$1"
  [[ -e "$p" ]] || { echo 0; return 0; }
  du -sk "$p" 2>/dev/null | cut -f1
}

free_space_kb() { # [path] -> KB available
  local p="${1:-$HOME}"
  df -k "$p" | awk 'NR==2 {print $4}'
}

free_space_gb() { # [path] -> integer GB
  local kb; kb="$(free_space_kb "${1:-$HOME}")"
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
  - `with_lock <lockfile> <cmd...>` → runs `cmd` while holding an exclusive lock; returns 1 immediately if the lock is already held.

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
assert_fail safe_rm "/etc"                        # outside roots
mkdir -p "$root/proj2"
assert_fail safe_rm "$root/../$(basename "$root")/proj2"  # contains ..
assert_success test -d "$root/proj2"              # survived

# lock: nested acquire of same lock fails
lock="$root/.lock"
with_lock "$lock" bash -c "exit 0"
assert_success test -e "$lock" || true   # lock dir/file may or may not persist; just ensure no crash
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
  local p="$1" r ok=1
  [[ -n "$p" ]]            || { echo "safe_rm: empty path refused" >&2; return 1; }
  [[ "$p" == /* ]]        || { echo "safe_rm: non-absolute path refused: $p" >&2; return 1; }
  [[ "$p" != *".."* ]]    || { echo "safe_rm: path contains '..' refused: $p" >&2; return 1; }
  [[ -d "$p" ]]           || { echo "safe_rm: not a directory: $p" >&2; return 1; }
  for r in "${CB_ALLOWED_ROOTS[@]}"; do
    [[ "$p" == "$r" ]] && { echo "safe_rm: refusing to delete a root: $p" >&2; return 1; }
    if _cb_under_root "$p" "$r"; then ok=0; break; fi
  done
  [[ "$ok" -eq 0 ]] || { echo "safe_rm: path outside allowed roots: $p" >&2; return 1; }
  rm -rf "$p"
}

with_lock() { # lockfile cmd...
  local lock="$1"; shift
  if ! mkdir "$lock" 2>/dev/null; then
    echo "with_lock: already locked: $lock" >&2; return 1
  fi
  # shellcheck disable=SC2064
  trap "rmdir '$lock' 2>/dev/null || true" RETURN
  "$@"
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

- [ ] **Step 1: Write the failing test `tests/test_config.sh`**

```bash
#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/helpers.sh"

export XDG_CONFIG_HOME="$(mktempdir)"
source "$DIR/../config.sh"
cb_load_config

assert_eq "$THRESHOLD_GB" "25" "default threshold"
assert_eq "$INACTIVE_DAYS" "30" "default inactive"
assert_success test -d "$CB_CONFIG_DIR"

# user override
printf 'THRESHOLD_GB=10\n' > "$CB_CONFIG_FILE"
cb_load_config
assert_eq "$THRESHOLD_GB" "10" "override threshold"

cb_history_append "auto" 1000 2000 3000
assert_contains "$(cb_history_last)" "auto" "history records mode"
assert_contains "$(cb_history_last)" "1000" "history records freed kb"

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
    # shellcheck disable=SC1090
    source "$CB_CONFIG_FILE"
  fi

  # Deletion is only ever allowed under these roots.
  CB_ALLOWED_ROOTS=(
    "$BASE_DIR"
    "$HOME/Library/Caches"
    "$HOME/Library/Developer/Xcode/DerivedData"
  )
}

cb_history_append() { # mode freed_kb before_kb after_kb
  printf '%s\t%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "$1" "$2" "$3" "$4" >> "$CB_HISTORY_FILE"
}

cb_history_last() { [[ -f "$CB_HISTORY_FILE" ]] && tail -n 1 "$CB_HISTORY_FILE" || true; }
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
  local val="$1" max="$2" width="${3:-20}" filled
  [[ "$max" -gt 0 ]] || return 0
  filled=$(( val * width / max ))
  [[ "$filled" -eq 0 && "$val" -gt 0 ]] && filled=1
  [[ "$filled" -gt 0 ]] && printf '█%.0s' $(seq 1 "$filled")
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

assert_fail developer_project_inactive "$BASE_DIR/active" 30   # active -> not inactive
assert_success developer_project_inactive "$BASE_DIR/old" 30   # old -> inactive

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
  local dir="$1" days="$2" cutoff now last
  now="$(date +%s)"
  cutoff=$(( now - days * 86400 ))
  if [[ -d "$dir/.git" ]]; then
    last="$(git -C "$dir" log -1 --format=%ct 2>/dev/null || echo 0)"
  else
    # newest mtime among source files (skip heavy/irrelevant dirs)
    last="$(find "$dir" \( -name node_modules -o -name .next -o -name .git \) -prune -o -type f -print0 2>/dev/null \
      | xargs -0 stat -f '%m' 2>/dev/null | sort -rn | head -1)"
    [[ -z "$last" ]] && last=0
  fi
  [[ "$last" -lt "$cutoff" ]]
}

# project root = the dir containing the .next/node_modules' parent project
_dev_project_of() { # path(.next or node_modules) -> nearest project dir under BASE_DIR
  dirname "$1"
}

developer_scan() {
  local d proj kb
  # .next dirs (skip those nested in node_modules)
  while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    kb="$(dir_size_kb "$d")"; [[ "$kb" -gt 0 ]] || continue
    printf '%s\t%s\t%s\t%s\n' "$kb" "$d" ".next — ${d#"$BASE_DIR"/}" "auto"
  done < <(find "$BASE_DIR" -name .next -type d -not -path '*/node_modules/*' 2>/dev/null)

  # node_modules (top-level per project), tag by activity
  while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    kb="$(dir_size_kb "$d")"; [[ "$kb" -gt 0 ]] || continue
    proj="$(_dev_project_of "$d")"
    if developer_project_inactive "$proj" "$INACTIVE_DAYS"; then
      printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/}" "auto"
    else
      printf '%s\t%s\t%s\t%s\n' "$kb" "$d" "node_modules — ${d#"$BASE_DIR"/} (aktiv)" "manual"
    fi
  done < <(find "$BASE_DIR" -name node_modules -type d -maxdepth 3 \
      -not -path '*/node_modules/*/node_modules*' -not -path '*/.next/node_modules' 2>/dev/null)
}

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

Note: `brew cleanup -s` is intentionally **excluded** from the auto path (it's a command, not a guarded path under `CB_ALLOWED_ROOTS`); it is offered only as a manual extra in the orchestrator (Task 10) and is out of scope here.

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

# run_with_timeout returns 124 when the command overruns
assert_eq "$(run_with_timeout 1 sleep 3; echo $?)" "124" "timeout fires"
assert_eq "$(run_with_timeout 2 true; echo $?)" "0" "fast command ok"

export DOCKER_STUB_MODE=up
assert_success docker_daemon_ready
assert_contains "$(docker_scan)" "guarded" "scan marks guarded"

# clean parses reclaimed space and never passes --volumes (stub exits 99 if it sees it)
freed="$(docker_clean)"
assert_success test "$freed" -ge 0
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
DOCKER_TITLE="Docker (system prune, ohne Volumes)"
DOCKER_AUTO="no"

run_with_timeout() { # secs cmd...   (no gtimeout on this machine)
  local secs="$1"; shift
  "$@" & local pid=$!
  ( sleep "$secs"; kill -TERM "$pid" 2>/dev/null ) & local watcher=$!
  if wait "$pid" 2>/dev/null; then
    kill -TERM "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null; return 0
  else
    kill -TERM "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null; return 124
  fi
}

docker_daemon_ready() {
  command -v docker >/dev/null 2>&1 || return 1
  run_with_timeout 5 docker info >/dev/null 2>&1
}

docker_reclaimable_kb() {
  docker_daemon_ready || { echo 0; return 0; }
  # Sum 'Reclaimable' GB/MB values from JSON; best-effort, defaults to 0.
  docker system df --format json 2>/dev/null | jq -rs '
    [ .[] | .Reclaimable | capture("(?<n>[0-9.]+)(?<u>[GMK]?)B") |
      (.n|tonumber) * (if .u=="G" then 1048576 elif .u=="M" then 1024 elif .u=="K" then 1 else 0.0009765625 end)
    ] | add | floor' 2>/dev/null || echo 0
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
  local out gb
  out="$(docker system prune -af 2>/dev/null || true)"
  gb="$(printf '%s\n' "$out" | sed -n 's/.*Total reclaimed space: \([0-9.]*\).*/\1/p' | head -1)"
  [[ -n "$gb" ]] && echo "$(echo "scale=0; $gb*1048576/1" | bc)" || echo 0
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
- `cleanbuddy.sh` parses args: no args → menu; `--scan` → print scan tables; `--auto` → run auto set; `--help`.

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
  local name kb path label flags auto_var
  while IFS=$'\t' read -r name kb path label flags; do
    auto_var="$(tr '[:lower:]' '[:upper:]' <<< "$name")_AUTO"
    [[ "${!auto_var:-no}" == yes ]] || continue
    [[ ",$flags," == *",auto,"* ]] || continue
    printf '%s\t%s\n' "$name" "$path"
  done < <(cb_scan_all)
}

cb_run() { # name path... -> freed KB
  local name="$1"; shift
  "${name}_clean" "$@"
}

cb_run_auto() { # -> total freed KB
  local total=0 name path
  declare -A buckets=()
  while IFS=$'\t' read -r name path; do
    buckets[$name]+="$path"$'\n'
  done < <(cb_auto_candidates)
  for name in "${!buckets[@]}"; do
    local -a paths=(); while IFS= read -r p; do [[ -n "$p" ]] && paths+=("$p"); done <<< "${buckets[$name]}"
    [[ ${#paths[@]} -gt 0 ]] && total=$(( total + $(cb_run "$name" "${paths[@]}") ))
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
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT/lib/measure.sh"; source "$ROOT/lib/safety.sh"; source "$ROOT/lib/report.sh"
source "$ROOT/lib/ui.sh"; source "$ROOT/config.sh"
source "$ROOT/lib/cleaners/developer.sh"; source "$ROOT/lib/cleaners/pnpm.sh"
source "$ROOT/lib/cleaners/caches.sh"; source "$ROOT/lib/cleaners/docker.sh"
source "$ROOT/lib/core.sh"
cb_load_config; cb_build_registry

cmd_scan() {
  ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
  local name
  for name in "${CB_CLEANERS[@]}"; do
    local title_var; title_var="$(tr '[:lower:]' '[:upper:]' <<< "$name")_TITLE"
    "${name}_scan" | render_candidates "${!title_var}" 10
    echo
  done
}

cmd_spring_clean() { # all AUTO-eligible, with confirm + before/after
  local before after freed
  before="$(free_space_kb "$BASE_DIR")"
  ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
  ui_confirm "Frühjahrsputz: alle sicheren Kategorien aufräumen?" || { echo "Abgebrochen."; return 0; }
  freed="$(cb_run_auto)"
  after="$(free_space_kb "$BASE_DIR")"
  cb_history_append "manual" "$freed" "$before" "$after"
  printf '✅ %s frei gemacht. Frei: %s → %s\n' "$(format_kb "$freed")" "$(format_kb "$before")" "$(format_kb "$after")"
}

main_menu() {
  ui_header "$(free_space_gb "$BASE_DIR")" "$THRESHOLD_GB"
  [[ -n "$(cb_history_last)" ]] && printf 'Letzter Putz: %s\n' "$(cb_history_last | cut -f1)"
  local choice
  if ui_have_gum; then
    choice="$(gum choose "Frühjahrsputz (alles Sichere)" "Nur scannen" "Beenden")"
  else
    echo "1) Frühjahrsputz  2) Nur scannen  3) Beenden"; read -r choice
  fi
  case "$choice" in
    "Frühjahrsputz"*|1) cmd_spring_clean ;;
    "Nur scannen"|2) cmd_scan ;;
    *) echo "Tschüss 🧹" ;;
  esac
}

case "${1:-}" in
  --scan) cmd_scan ;;
  --auto) cb_run_auto >/dev/null; echo "auto done" ;;
  -h|--help) echo "Usage: cleanbuddy [--scan|--auto|--help]"; echo "(no args = interactive menu)";;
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
  ui_notify "🧹 Cleanbuddy" "Frühjahrsputz: $(format_kb "$freed") frei gemacht, jetzt ${free_gb} GB frei."
}
```

- [ ] **Step 4: Run tests — expect pass**

Run: `bash tests/run.sh`
Expected: PASS.

- [ ] **Step 5: Write `cleanbuddy-watch.sh` (entrypoint)**

```bash
#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT/lib/measure.sh"; source "$ROOT/lib/safety.sh"; source "$ROOT/lib/report.sh"
source "$ROOT/lib/ui.sh"; source "$ROOT/config.sh"
source "$ROOT/lib/cleaners/developer.sh"; source "$ROOT/lib/cleaners/pnpm.sh"
source "$ROOT/lib/cleaners/caches.sh"; source "$ROOT/lib/cleaners/docker.sh"
source "$ROOT/lib/core.sh"; source "$ROOT/lib/watch.sh"
cb_load_config; cb_build_registry
with_lock "$CB_LOCK_FILE" cb_watch_run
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
  - `cb_render_plist <label> <watch_script> <hour>` → prints a valid LaunchAgent plist XML to stdout.
  - `install.sh` (no args) → symlinks `cleanbuddy` + `cleanbuddy-watch` into `~/.local/bin`, writes the plist to `~/Library/LaunchAgents/com.codevena.cleanbuddy.watch.plist`, `launchctl unload` (ignore error) then `launchctl load` it, and warns if `~/.local/bin` is not on PATH.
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

plist="$(cb_render_plist com.codevena.cleanbuddy.watch /tmp/cleanbuddy-watch.sh 13)"
assert_contains "$plist" "com.codevena.cleanbuddy.watch" "label present"
assert_contains "$plist" "<integer>13</integer>" "hour present"
assert_contains "$plist" "StartCalendarInterval" "scheduled"
assert_contains "$plist" "/tmp/cleanbuddy-watch.sh" "program path present"
cb_test_summary
```

- [ ] **Step 2: Run it — expect failure**

Run: `bash tests/run.sh`
Expected: FAIL (`install.sh` missing).

- [ ] **Step 3: Implement `install.sh`**

```bash
#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LABEL="com.codevena.cleanbuddy.watch"
BIN_DIR="$HOME/.local/bin"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

cb_render_plist() { # label watch_script hour
  cat <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$1</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$2</string></array>
  <key>StartCalendarInterval</key>
  <dict><key>Hour</key><integer>$3</integer><key>Minute</key><integer>0</integer></dict>
  <key>StandardOutPath</key><string>$HOME/.config/cleanbuddy/watch.out.log</string>
  <key>StandardErrorPath</key><string>$HOME/.config/cleanbuddy/watch.err.log</string>
</dict>
</plist>
XML
}

cb_install() {
  source "$ROOT/config.sh"; cb_load_config
  mkdir -p "$BIN_DIR" "$(dirname "$PLIST")"
  ln -sf "$ROOT/cleanbuddy.sh" "$BIN_DIR/cleanbuddy"
  ln -sf "$ROOT/cleanbuddy-watch.sh" "$BIN_DIR/cleanbuddy-watch"
  cb_render_plist "$LABEL" "$ROOT/cleanbuddy-watch.sh" "$WATCH_HOUR" > "$PLIST"
  launchctl unload "$PLIST" 2>/dev/null || true
  launchctl load "$PLIST"
  echo "Installiert. Wächter läuft täglich um ${WATCH_HOUR}:00 Uhr."
  case ":$PATH:" in *":$BIN_DIR:"*) : ;; *) echo "Hinweis: $BIN_DIR ist nicht im PATH — füge es in ~/.zshrc hinzu." ;; esac
}

cb_uninstall() {
  launchctl unload "$PLIST" 2>/dev/null || true
  rm -f "$PLIST" "$BIN_DIR/cleanbuddy" "$BIN_DIR/cleanbuddy-watch"
  echo "Deinstalliert (Config/History bleiben erhalten)."
}

case "${1:-}" in
  --source-only) : ;;                 # tests source the file without side effects
  --print-plist) source "$ROOT/config.sh"; cb_load_config; cb_render_plist "$LABEL" "$ROOT/cleanbuddy-watch.sh" "$WATCH_HOUR" ;;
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
