# Review record — developer cleaner: pass `-b -w` to `lsof` so stale network mounts cannot block `.next` scans (2026-11-14)

Plan: `docs/superpowers/plans/2026-11-14-lsof-nonblocking.md` (plan gate R1 PASS 0/0/1; mapping at
the plan's end). Base `master` `f81374d`. Path: Standard. Reviewers: executing and reading reviewer
subagents. Reviewer evidence below is quoted with temporary directories shortened to `$TMPDIR/…`.

## Static gates (final tree)

| Gate | Result |
| --- | --- |
| `bash tests/test_developer.sh` | RC 0, 53 checks, 0 failures |
| `bash tests/run.sh` | RC 0, ALL PASS |
| `shellcheck -x lib/cleaners/developer.sh tests/test_developer.sh tests/stubs/lsof` | RC 0 |

No run of the real cleaner or watcher against real directories; every test uses a `mktemp` `BASE_DIR`.

## Test first

With `tests/stubs/lsof` updated to require `-b -w -a -p <PID> -d cwd -Fn` before updating
`lib/cleaners/developer.sh`, `bash tests/test_developer.sh` failed 2 of 53 checks (`real: one match
-> its cwd` and `real: first PID vanished, second live -> second cwd, rc 0`). GREEN (53 checks, 0
failures) after changing `lib/cleaners/developer.sh` to pass `-b -w`.

## DoD round 1 — A FAIL 0/1/0, B PASS 0/0/2

| ID | Location | Claim | Slots | Fix | Test | Judgement |
| --- | --- | --- | --- | --- | --- | --- |
| D1-1 | `tests/test_developer.sh:182-183` | `assert_fail "$DIR/stubs/lsof" -a -p 111 -d cwd -Fn 2>/dev/null` omits `env LSOF_STUB_CWDS="111 /p"`, so `tests/stubs/lsof` exits 1 ("vanished PID") even when mutated to accept `-a -p 111 -d cwd -Fn`, and trailing redirections on `assert_fail`/`assert_success` silence test output (`tests/helpers.sh` already redirects command output internally). | (A WARN) | Pass `env LSOF_STUB_CWDS="111 /p"` to `assert_fail` as well and remove the trailing redirections on lines 182–183. | Kein separater Test (der Befund betraf die neue Test-Assertion selbst; in Runde 2 per Mutation der Stub-Datei als RED verifiziert). | confirmed |

INFO not adopted: `docs/superpowers/plans/2026-11-14-lsof-nonblocking.md` untracked in the payload
(staged and committed in the docs commit following `f81374d` convention); `lsof -b` trade-off when a
process `cwd` itself resides on a blocking filesystem (acceptable and intended for local developer
directories).

Gate-Verdict: dod R1 A FAIL 0/1/0
Gate-Verdict: dod R1 B PASS 0/0/2

## DoD round 2 (delta) — A PASS 0/0/1, B PASS 0/0/1

No findings at CRITICAL or WARN; D1-1 verified closed. INFO not adopted: parenthetical RED count
phrasing in `docs/superpowers/plans/2026-11-14-lsof-nonblocking.md:57` (2 RED when `tests/stubs/lsof`
is reverted before `developer.sh` is updated).

Gate-Verdict: dod R2 A PASS 0/0/1
Gate-Verdict: dod R2 B PASS 0/0/1

## Going live

Merging into `master` is the deployment (the watcher runs the master working tree). Merge only with
the maintainer's approval.

## Slot A evidence, round 1

- ran: `cd "$TMPDIR" && /usr/sbin/lsof -a -p $$ -d cwd -Fn 2>/dev/null | sed -n 's/^n//p'` -> `$TMPDIR-physical` (rc=0)
- ran: `cd "$TMPDIR" && /usr/sbin/lsof -b -w -a -p $$ -d cwd -Fn 2>/dev/null | sed -n 's/^n//p'` -> `$TMPDIR-physical` (rc=0, identical physical cwd)
- ran: `git rev-parse --short HEAD` -> `f81374d`
- recomputed: `lsof -b -a -p $$ -d cwd -Fn` avoided kernel operations count on stderr -> `64` (matches plan's `64 avoided kernel operations on stderr`)
- recomputed: `bash tests/test_developer.sh` check count on unmutated tree -> `53 checks, 0 failures` (rc=0, matches plan's `53 checks, 0 failures`)
- mutation: `tests/test_developer.sh` with `lib/cleaners/developer.sh` mutated to `lsof -a -p "$pid" -d cwd -Fn` -> RED (`53 checks, 2 failures`: `real: one match -> its cwd` and `real: first PID vanished, second live -> second cwd, rc 0`) in copy `$TMPDIR/cb-review.qRG1vl` (cleaned up)
- mutation: `tests/test_developer.sh:183` (`assert_success env LSOF_STUB_CWDS="111 /p" "$DIR/stubs/lsof" -b -w -a -p 111 -d cwd -Fn`) with `tests/stubs/lsof` mutated back to `-a -p` (`$# -ne 6`, `want="$3"`) -> RED (`NOT success: ... exit 2`) in copy `$TMPDIR/cb-review.qRG1vl` (cleaned up)
- mutation: `tests/test_developer.sh:182` (`assert_fail "$DIR/stubs/lsof" -a -p 111 -d cwd -Fn 2>/dev/null`) with `tests/stubs/lsof` mutated back to accept `-a -p` -> GREEN (`ok fail: .../tests/stubs/lsof -a -p 111 -d cwd -Fn` because `LSOF_STUB_CWDS` is unset so the stub exits 1 for missing PID instead of exit 0) in copy `$TMPDIR/cb-review2.rp9haN` (cleaned up)

## Slot A evidence, round 2

- ran: `shasum -a 256 .review/payload.diff` -> `af121fe2e4b99a55c35d1b004b6eefb44f8cc600521bba58cea86279c5e9b575`
- recomputed: `bash tests/test_developer.sh` on unmutated copy -> `53 checks, 0 failures` (rc=0; both `ok  fail: env LSOF_STUB_CWDS=111 /p .../tests/stubs/lsof -a -p 111 -d cwd -Fn` and `ok  success: env LSOF_STUB_CWDS=111 /p .../tests/stubs/lsof -b -w -a -p 111 -d cwd -Fn` printed to stdout)
- mutation: `tests/test_developer.sh:182` (`assert_fail env LSOF_STUB_CWDS="111 /p" "$DIR/stubs/lsof" -a -p 111 -d cwd -Fn`) with `tests/stubs/lsof` mutated back to `-a -p` (`$# -ne 6`, `want="$3"`) -> RED (`NOT fail: env LSOF_STUB_CWDS=111 /p .../tests/stubs/lsof -a -p 111 -d cwd -Fn (expected non-zero)`) in copy `$TMPDIR/cb-review-r2.eZ17lC` (cleaned up)
- mutation: `tests/test_developer.sh:183` (`assert_success env LSOF_STUB_CWDS="111 /p" "$DIR/stubs/lsof" -b -w -a -p 111 -d cwd -Fn`) with `tests/stubs/lsof` mutated back to `-a -p` (`$# -ne 6`, `want="$3"`) -> RED (`NOT success: env LSOF_STUB_CWDS=111 /p .../tests/stubs/lsof -b -w -a -p 111 -d cwd -Fn (exit 2)`) in copy `$TMPDIR/cb-review-r2.eZ17lC` (cleaned up)
- mutation: `tests/test_developer.sh` with `lib/cleaners/developer.sh` mutated back to `lsof -a -p "$pid" -d cwd -Fn` -> RED (`53 checks, 2 failures`: `real: one match -> its cwd` and `real: first PID vanished, second live -> second cwd, rc 0`) in copy `$TMPDIR/cb-review-r2.eZ17lC` (cleaned up)
