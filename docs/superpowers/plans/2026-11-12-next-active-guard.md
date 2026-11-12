# Developer cleaner: never delete a `.next` that is in use

Date: 2026-11-12. Base: `master` `7fa245f`. Branch `fix/next-active-guard`, in its own
worktree. Decided by the maintainer on 2026-11-12: skip a `.next` that is
younger than about an hour or belongs to a running `next` process.

## Problem

`lib/cleaners/developer.sh:developer_scan` lists every `.next` under `BASE_DIR` as `auto` ("always safe (pure build
cache) — no activity check needed", line 39). The hourly watcher (`com.codevena.cleanbuddy.watch`, runs
`cleanbuddy-watch.sh` from the master working tree) therefore deletes a `.next` while `next build` writes into it.
Measured 2026-11-12 16:44: a project's `next build` failed with ENOENT on `.next/server/app/_not-found/page.js.nft.json`
during "Collecting build traces"; `~/.config/cleanbuddy/watch.err.log` (16:44:34) names that project's `.next`. A
`next start` server only reads its `.next`, so deleting an old one under it breaks a running server as well.

## Change

In `developer_scan`, both modes, a `.next` is not emitted when either holds:

1. **Recent:** any entry inside it has an mtime within the last `DEV_NEXT_RECENT_MINUTES=60` minutes
   (`find "$d" -mmin -60 -print -quit`; the first hit stops the walk). A running build or `next dev` writes
   continuously, so this covers them.
2. **In use:** its project directory (`dirname` of the `.next`, resolved with `pwd -P`) is the working directory
   of a running `next` process, or contains it (`[[ "$cwd" == "$proj" || "$cwd" == "$proj"/* ]]`, so a process in
   `busy2` does not count for `busy`). `lsof` reports physical paths while `find` yields logical ones
   (`/var/…` against `/private/var/…`), so both sides are compared physically. New function
   `_dev_running_next_dirs` prints the cwd of every process whose command line matches
   `next-server|next-build|next (build|dev|start)|bin/next( |$)` (`pgrep -f`, PIDs only, then
   `lsof -a -p PID -d cwd -Fn`) and always returns 0: `pgrep` exits 1 when nothing matches (the normal case) and
   `lsof` exits 1 when the PID is gone, which would otherwise abort `cleanbuddy.sh --scan` under `set -e`; every
   per-PID `lsof` call is guarded on its own, so one vanished PID does not drop the cwds of the PIDs after it. `lsof`
   runs only when `pgrep` matched. `pgrep`/`lsof` stderr goes to `/dev/null` (no "command not found" in launchd's
   err log on every run). Its output is never logged (a process command line can carry secrets).

Both checks live in one function `developer_next_in_use <dir> <running-cwds>` (0 = in use; the second argument is
the newline-separated output of `_dev_running_next_dirs`). `developer_scan` computes the cwd list once per call
(one `pgrep` + `lsof` round costs about 0.07 s, measured in plan gate R2) and passes it for every `.next`.
`developer_clean` re-checks every `.next` right before `safe_rm` (after `dir_size_kb`, the tightest placement) with a
freshly computed list: between scan and deletion lie the whole `node_modules` pass in the watcher and, in the TUI,
the preview and the confirmation. A `.next` that became busy in between is skipped and counts 0 freed.

Deliberate limits, fail-open: without `pgrep`/`lsof` rule 2 protects nothing (rule 1 still applies); a
`next start <dir>` whose cwd lies outside the project, a server inside Docker and processes of other users are not
seen. A process in a linked worktree under the project also protects the project's own `.next` (over-protection,
harmless).

Everything else stays: `node_modules` rules, `safe_rm`, the watcher, the TUI. A skipped `.next` is simply absent from
the scan, the same way a zero-size one already is. Documentation follows the behaviour: the `.next` row in
`README.md` (line 64, "always safe") names the two skip rules, and `demo/fixture.sh` ages its `.next` trees
(`touch -t`), so a demo recorded within an hour of building the fixture still shows `.next` candidates.

## Test first (`tests/test_developer.sh`)

- The existing fixture `active/.next` is fresh (written by the test), so the assertions at lines 54 and 78 would
  stop holding. Age it (`touch -t 202001010000` on every entry including subdirectories) so it stays the "old,
  deletable `.next`" case.
- New `fresh/.next` with a file written now → absent from `developer_scan` and from `developer_scan auto`.
  Guarded quantity: emitted WITHOUT the change, absent WITH it.
- New `busy/.next`, aged like `active/.next`, with `_dev_running_next_dirs` stubbed to print `$BASE_DIR/busy` →
  absent from both scans; the aged `active/.next` in the same run is still listed (the stub must not hide
  everything). Guarded quantity: emitted WITHOUT the change, absent WITH it.
- A subdirectory cwd (`$BASE_DIR/busy/sub`) counts as in use too; a cwd in the sibling `$BASE_DIR/busy2` does not:
  `busy/.next` stays listed (negative test against a missing `/` separator).
- Default stub in the test prints nothing, defined after the `source` lines, so a real `next` process on the
  machine cannot influence the suite; the busy stub prints the physical path (`pwd -P`). The busy tests assert the
  precondition that `BASE_DIR` differs from its `pwd -P` form (true for macOS `$TMPDIR`), so they can never stop
  discriminating between logical and physical comparison unnoticed.
- `developer_clean` on an aged `.next` that a stub marks busy, and on a fresh one: neither is deleted, freed 0;
  an aged idle one is deleted as today. Guarded quantity: deleted WITHOUT the change, kept WITH it.
- The real `_dev_running_next_dirs` with PATH stubs `tests/stubs/pgrep` and `tests/stubs/lsof` (existing
  convention, like docker and pnpm): no match (`pgrep` exit 1) → empty output, exit 0; a vanished PID (`lsof`
  exit 1) → skipped, exit 0; one match → its cwd; first PID vanished and second live → the second cwd is printed,
  run under `bash -euo pipefail -c` (the callers' errexit; the test file itself runs without `-e`). Because the
  default stub replaces the real function, these cases re-source `developer.sh` in a subshell with the PATH stubs,
  with a `# shellcheck source=` directive on that line.

Expected RED before the change: every new assertion except the busy2 negative test and the aged `active/.next`
checks — fresh and busy absent from both scans, the busy/sub case, the `developer_clean` busy/fresh assertions, and
all real-function cases (the function does not exist yet).

## Gates

`bash tests/run.sh` (all suites, ALL PASS), `shellcheck -x` on the changed files (plain `shellcheck` is already
red on the base, SC2034). No run of the real cleaner or watcher
against `~/Developer`; the suite works in `mktemp` directories with `CB_ALLOWED_ROOTS` set to them.

## Going live

The watcher executes the master working tree directly, so merging into `master` is the deployment. Merge and push
only with the maintainer's approval. After the merge: check the next watcher run in `~/.config/cleanbuddy/watch.err.log` and
`watch.out.log` for errors.

## Rollback

Revert the commit on `master`.

Out of scope, pre-existing: nested `.next/standalone/…/.next` directories are listed as their own entries (the
`safe_rm: not a directory` line of 16:44 comes from that).

## Plan gate

Reviewer: executing Claude Opus subagent (Codex locked until 2026-11-17).

### Round 1 — FAIL 0/3/9

| ID | Location | Claim | Slot, severity | Fix | Judgement |
| --- | --- | --- | --- | --- | --- |
| P1-1 | Change | The guard ran only in the scan; `developer_clean` deletes later without re-checking (watcher: whole node_modules pass in between; TUI: preview and confirmation, unbounded). A build started in that window brings the incident back. | A WARN | One `developer_next_in_use`, re-checked in `developer_clean` before `safe_rm`, with a test. | confirmed |
| P1-2 | Change, tests | The real `_dev_running_next_dirs` ran in no test; `pgrep` exits 1 without a match and `lsof` exits 1 for a vanished PID, and a naive version aborted `cleanbuddy.sh --scan` with rc 1 (demo). | A WARN | Always return 0; test it through PATH stubs for `pgrep` and `lsof`. | confirmed |
| P1-3 | Change, tests | `lsof` prints the physical cwd, `find` the logical path; with real `pgrep`/`lsof` a `next-server` in `busy` was not recognised under a symlinked `BASE_DIR`, and the planned stub would pin the wrong form. | A WARN | Compare `pwd -P` paths; the stub prints the physical path. | confirmed |

INFO, adopted: only lines 54 and 78 flip (not 83); `next-build` process title of Next 16 in the pattern; limits and
fail-open stated; `shellcheck -x`; age subdirectories; stub after `source`; nested standalone `.next` noted as
pre-existing. INFO: `pgrep -fl` showed that process command lines on a development machine can carry credentials; the
implementation uses `pgrep -f` without `-l` and never logs process output.

Gate-Verdict: plan R1 A FAIL 0/3/9

### Round 2 (delta) — PASS 0/0/10

No findings at CRITICAL or WARN. Measured in a scratch copy with a prototype and the planned tests (38 checks, 0
failures): each of the three R1 fixes goes RED when removed (re-check in `developer_clean`: 4 RED; `pwd -P`: 5 RED,
also end to end with real `pgrep`/`lsof`, an own probe process and a symlinked `BASE_DIR`; naive non-zero variants
of `_dev_running_next_dirs` fail the stub cases). All deletion paths (watcher, CLI `--auto`, TUI Spring Clean, TUI
Select) reach `developer_clean` through `cb_run`; the PATH stubs do not leak into other suites.

INFO, adopted above: per-PID `lsof` guard plus a "first PID vanished, second live" case under `bash -euo pipefail`;
`/` separator for "contains" plus the busy2 negative test; precondition that `BASE_DIR` is logical; real-function
cases re-source `developer.sh` in a subshell with a `# shellcheck source=` directive; the complete expected RED set;
the cwd list computed once per scan, `lsof` only after a `pgrep` match; `pgrep`/`lsof` stderr to `/dev/null`;
README row and `demo/fixture.sh` aging; re-check after `dir_size_kb`, right before `safe_rm`. INFO, no change: the
remaining scan-to-delete window between re-check and `rm -rf` is inherent.

Gate-Verdict: plan R2 A PASS 0/0/10
