# Review record — developer cleaner: never delete a `.next` that is in use (2026-11-12)

Plan: `docs/superpowers/plans/2026-11-12-next-active-guard.md` (plan gate R1 FAIL 0/3/9, R2 PASS 0/0/10; mapping at
the plan's end). Base `master` `7fa245f`. Path: Standard. Reviewers: executing and reading Claude Opus subagents
(the usual second-vendor reviewers were unavailable). Reviewer evidence below is quoted with local paths shortened
(`~` for the home directory, `$TMPDIR/…` for temporary directories).

## Static gates (final tree)

| Gate | Result |
| --- | --- |
| `bash tests/test_developer.sh` | RC 0, 51 checks, 0 failures |
| `bash tests/run.sh` | RC 0, ALL PASS |
| `shellcheck -x lib/cleaners/developer.sh tests/test_developer.sh tests/stubs/pgrep tests/stubs/lsof demo/fixture.sh` | RC 0 |

No run of the real cleaner or watcher against real directories; every test uses a `mktemp` `BASE_DIR`.

## Test first

On the unchanged `developer.sh` the new tests failed 13 of 40 checks: fresh `.next` absent from both scans (2),
busy `.next` absent from both scans and the cwd-below-project case (3), `developer_clean` keeps busy and fresh and
frees 0 (4), the real `_dev_running_next_dirs` cases (4). GREEN after the change. The pattern test added in DoD
round 2 was RED on the old pattern at `node /p/node_modules/.bin/next` before the pattern change.

## DoD round 1 — A FAIL 0/1/11, B PASS 0/0/10

| ID | Location | Claim | Slots | Fix | Test | Judgement |
| --- | --- | --- | --- | --- | --- | --- |
| D1-1 | plan document | The plan is part of the change and goes to a public repository; it carried local paths, private project names and a note that a development server's command line contained credentials (no values). No later gate catches this; secret scanners only see values. | A WARN, B INFO | Paths, project names and the credential note replaced by neutral wording. | none: document content; a search for local paths, private project names and credential terms in every file of the change finds nothing (verified by both slots in round 2) | confirmed |

INFO adopted (reviewed in round 2): the process pattern got its own test (six process-table forms must match,
three must not); the alternative `/bin/next` became `bin/next( |$)` so npm's `node_modules/.bin/next` matches;
the 60-minute window got a test (changed 30 minutes ago: skipped; 90 minutes ago: listed). Mutations in a copy,
each RED: window 1 min, window 120 min, `-mtime` for `-mmin`, a never-matching pattern, the old `/bin/next`.
INFO not adopted: re-check also for `node_modules` (only more conservative); the equivalent `return 0` mutant;
per-call `|| true` as defence in depth; the TMPDIR-dependent precondition (macOS-only tool, fails loudly); the
stub accepting `pgrep -f -l` (it never prints command lines); no `chmod +x` of the stubs in the test (git records
100755); the 20-hour watcher cooldown after a 0-KB run; untested stderr silencing; `lsof` on unreachable network
mounts (unmeasured); the silent skip in the TUI.

Gate-Verdict: dod R1 A FAIL 0/1/11
Gate-Verdict: dod R1 B PASS 0/0/10

## DoD round 2 (delta) — A PASS 0/0/8, B PASS 0/0/12

No findings at CRITICAL or WARN; D1-1 verified closed. INFO, not adopted (no change after round 2): the space
branch of `bin/next( |$)` has no own positive case (a `next <flags>` server is also seen through its `next-server`
child); the 30/90-minute fixtures pin the window to 31–90 minutes because macOS `find -mmin` truncates; the
30-minute fixture can fail falsely in the ambiguous fall-back hour once a year (only a false failure, never a
wrong deletion); the plan's "Test first" list does not name the two tests added in round 2.

Gate-Verdict: dod R2 A PASS 0/0/8
Gate-Verdict: dod R2 B PASS 0/0/12

## Going live

Merging into `master` is the deployment (the watcher runs the master working tree). Merge only with the
maintainer's approval; afterwards check the next watcher run in `~/.config/cleanbuddy/watch.err.log` and
`watch.out.log`.

## Slot A evidence, round 1

- ran: `shasum -a 256 .review/payload.diff` -> 6abbc002…41b55, equal to `.review/payload.sha`. The tracked part of the payload is byte-identical to `git diff HEAD` (216 lines), and the three new files equal the worktree files (the only difference is the payload's blank separator line).
- ran: `bash tests/test_developer.sh` -> rc 0, "40 checks, 0 failures"
- ran: `shellcheck -x lib/cleaners/developer.sh tests/test_developer.sh tests/stubs/pgrep tests/stubs/lsof demo/fixture.sh` -> rc 0 (shellcheck 0.11.0)
- ran: `scratchpad/e2e.sh <worktree>`. Setup: env -i, HOME, XDG_CONFIG_HOME and TMPDIR all in one `mktemp -d`, config `BASE_DIR=<T>/base` mode 600, PNPM/CACHES/DOCKER off, `CB_NOTIFY_DRYRUN=1`, PATH = tests/stubs first. A precheck sourced `config.sh` with `cb_load_config` and aborted unless BASE_DIR and every `CB_ALLOWED_ROOTS` entry lay under `<T>`; it passed. Even an ignored config would fall back to `<T>/home/Developer`. Fixture: idle/.next aged, busy/.next aged with busy/sub, fresh/.next new; logical B differs from physical. Results:
  - nomatch (pgrep exit 1): `--scan` rc 0, idle 1 / busy 1 / fresh 0; `--_scan-auto` rc 0, same counts; `cleanbuddy-watch.sh` rc 0, idle deleted, busy deleted, fresh kept, history "auto 200"; `--auto` rc 0 "auto done", same deletions.
  - vanished PID (pgrep 111, lsof exit 1): identical to nomatch, and stderr contains only the progress line.
  - live (pgrep "111 222", lsof only for 222 -> physical busy): `--scan` and `--_scan-auto` rc 0 with busy 0 / fresh 0 / idle 1; the watcher and `--auto` rc 0 with busy kept, fresh kept, idle deleted, freed 100.
- ran: `scratchpad/e2e-real.sh <worktree>` with REAL pgrep/lsof and an own probe, `exec -a "next-server (v0-dod)" sleep 120`, whose cwd was `<T>/base/busy/sub`. The pgrep pattern matched the probe PID (1); lsof cwd = `<T-physical>/base/busy/sub`; `_dev_running_next_dirs` gave 1 line under T. `--scan` and `--_scan-auto` rc 0 with busy 0, busy2 1, idle 1. Watcher rc 0: busy kept, busy2 and idle deleted, freed 200. After the probe was killed, the watcher deleted busy. Leftover probes: 0.
- ran: `scratchpad/pattern-probe.sh` with own sleep probes, output limited to PID membership. matched=1 for `next-build`, `next-server (v0-dod)`, `zz next build`, `zz next dev`, `zz next start` and `/x/node_modules/next/dist/bin/next`. matched=0 for `/x/node_modules/.bin/next`, `zz nextdev-v0dod` and `zz next-v0dod`. Leftover probes: 0.
- ran: own probe with cwd `$HOME` -> lsof cwd equals `cd $HOME && pwd -P` (firmlinked /Users path in the same form). A wrong-case cwd is reported by both lsof and `pwd -P` as the on-disk case `<T>/Proj`.
- ran: `/bin/bash` 3.2.57 with the stubs and `set -euo pipefail`: `_dev_running_next_dirs` rc 0, out `/live/proj`; `developer_next_in_use` gave in-use for a cwd below the project and free for an empty list.
- ran: stub argument checks under bash: pgrep `-fl x`, `-lf x`, `-l -f x`, `-f`, `-f x -l`, `-a -f x` -> rc 2; `-f -l` -> rc 0; `-f x` with no PIDs -> rc 1; with "7 8" -> "7|8". lsof `-a -p 7 -d cwd -Fn` -> `p7|fcwd|n/a b`; `-p 7 …`, `-Fpn`, an extra argument, or reordered arguments -> rc 2; an unknown PID -> rc 1.
- ran: `grep -rn 'pgrep|lsof|pkill' --include='*.sh'` -> only developer.sh uses pgrep and lsof (docker.sh uses pkill, which has no stub). Only test_docker.sh and test_pnpm.sh export `tests/stubs` on PATH, and neither sources developer.sh. run.sh starts each suite in its own `bash` process, and test_developer adds the stubs only inside the `real_running_dirs` subshell, so no leak.
- ran: installed plist PATH contains `/usr/bin` and `/usr/sbin`, so the watcher finds pgrep and lsof; the `hb` wrapper contains no `env -i` and no `PATH=` reset.
- ran: `scratchpad/demo-check.sh` with a scaled-down copy of `demo/fixture.sh` (ROOT and CFG rewritten to mktemp, abort if a `/tmp/cleanbuddy-demo` path remained). Results:
  - new fixture + new code: 4 `.next` listed as auto, 2 inactive node_modules auto, 2 active node_modules "(active) manual"; `--_scan-auto` gives 6 lines.
  - old fixture + old code (HEAD): identical lines, 6 auto lines.
  - old fixture + new code: all 4 `.next` missing, only 2 auto lines.
  - Conclusion: aging with `find -exec touch` is needed and keeps the demo's behaviour exactly.
- ran: `TMPDIR=<scratchpad> bash tests/test_developer.sh` -> 1 failure (the precondition `test <B> != <B>`). `TMPDIR=<scratchpad>/` -> 0 failures (the `//` makes the paths differ).
- ran: copy with `chmod -x` on tests/stubs/{pgrep,lsof} -> rc 1, 4 failures (all real-function cases), because real pgrep and lsof were used.
- recomputed: RED on the unchanged developer.sh (`git show HEAD:lib/cleaners/developer.sh` in a copy) -> 40 checks, 13 failures: fresh x2, busy x3, clean busy/fresh x4, real x4. That matches `impl-red.log`; "other aged .next still listed" does not fail on the base.
- recomputed: one `_dev_running_next_dirs` round on this machine -> 84 ms on average over 5 calls with 3 matched processes (plan: about 0.07 s).
- mutation: (a) no re-check in developer_clean -> RED 4 (clean busy/fresh) in copy scratchpad/mut-a_no_recheck
- mutation: (b) no `pwd -P` (`proj=$(dirname "$dir")`) -> RED 5 (busy x3, clean busy x2) in copy scratchpad/mut-b_no_pwdP
- mutation: (c) naive prefix `[[ $cwd == "$proj"* ]]` -> RED 1 (busy2 negative) in copy scratchpad/mut-c_naive_prefix
- mutation: (d) no recent-mtime rule -> RED 4 (fresh x2, clean fresh x2) in copy scratchpad/mut-d_no_recent
- mutation: (e) no per-PID lsof `|| true` -> RED 2 (vanished, first-vanished-second-live) in copy scratchpad/mut-e_no_perpid_guard
- mutation: (f) no pgrep `|| true` -> RED 1 (no match) in copy scratchpad/mut-f_no_pgrep_guard
- mutation: (h) scan guard line removed -> RED 5 in copy scratchpad/mut-h_no_scan_guard
- mutation: (i) re-check with an empty cwd list -> RED 2 in copy scratchpad/mut-i_clean_no_cwds
- mutation: (j) exact cwd match only, no subdirectory -> RED 1 (busy/sub) in copy scratchpad/mut-j_exact_only
- mutation: (k) `DEV_NEXT_RECENT_MINUTES=1` -> GREEN in copy scratchpad/mut-k_recent_1min
- mutation: (l) re-check applied to all paths -> GREEN in copy scratchpad/mut-l_recheck_all_paths
- mutation: (m) pattern `zzz-never` -> GREEN in copy scratchpad/mut-m_pattern_broken
- mutation: (g) trailing `return 0` removed -> GREEN (equivalent mutant) in copy scratchpad/mut-g_no_return0
- ran: cleanup -> all `mut-*` copies and their logs were removed from the scratchpad after the run. The harness scripts (`e2e.sh`, `e2e-real.sh`, `pattern-probe.sh`, `demo-check.sh`, `mut.sh`) remain in $TMPDIR/… for re-runs. `pgrep -f 'v0dod|v0-dod|zz next|/x/node_modules'` finds 0 probes, and the worktree is unchanged apart from this file.
- could-not-run: a real Next.js `next build`, `next dev` or `next start` to read their actual process titles -> printing real command lines is forbidden, and no Next project may be started here. The pattern was checked only against own probes plus a count of 3 real matching PIDs.
- could-not-run: scan time on the real ~/Developer (two tree walks per `.next`) -> touching ~/Developer is forbidden.

## Slot A evidence, round 2

- ran: `shasum -a 256 .review/payload.diff` -> cfab003b…e99, equal to `.review/payload.sha`
- ran: `git status --porcelain=v1 --ignored` -> 4 modified, 3 untracked (plan, stubs/lsof, stubs/pgrep), `.review/` ignored via `.gitignore:1` (committed)
- ran: case-insensitive term counts on `.review/payload.diff` for local home paths, the owner's name, private project and host names, credential and database terms, mail addresses and IPv4 addresses -> 0 each; `secret` 2 and `credential` 1 are generic sentences; `@` hits are hunk headers and the dummy test addresses
- ran: the same search on the 7 on-disk files of the change -> only generic secret/credential sentences, plus a pre-existing license line in README (outside the diff)
- ran: `git grep` for the owner's surname on master -> LICENSE and README (pre-existing); `git grep -i 'codex|opus|claude' master -- docs` -> none; `git log -3 --format='%an <%ae>'` -> pseudonym only
- ran: `git grep '~/Developer|watch\.err\.log|com\.codevena' master` -> already in master README, demo and the 2026-06-22 plan, so not new
- ran: `bash tests/test_developer.sh` -> 51 checks, 0 failures, rc 0; temp `cleanbuddy.*` dirs left: 0
- ran: `TZ=UTC bash tests/test_developer.sh` and `TZ=Pacific/Chatham bash tests/test_developer.sh` -> 51 checks, 0 failures each
- ran: `shellcheck -x lib/cleaners/developer.sh tests/test_developer.sh tests/stubs/pgrep tests/stubs/lsof demo/fixture.sh` -> rc 0
- ran: `bash -c 'type -t grep find'` -> file/file (the test uses /usr/bin BSD grep and find, not the Claude Code shell functions)
- ran: real-pgrep probe with own `( exec -a "<title>" sleep 60 ) &` processes plus two `/bin/bash <path ending in bin/next>` scripts in a mktemp dir. Only PID membership was checked, no command line printed, and all were killed afterwards. NEW pattern rc 0: next-server (v16.4.1), next-build (v16.4.1), `node /p/node_modules/.bin/next dev`, `node /p/node_modules/next/dist/bin/next build`, `node /p/node_modules/.bin/next` (+arg), `sh -c next build`, `npm exec next start`, script `…/node_modules/.bin/next`<end> and script `…/next/dist/bin/next`<end> all match. `nextcloud --background`, `vim next.config.js`, `node server.js`, `/opt/x/bin/nextcloud` and `node …/next-sitemap/bin/next-sitemap.mjs` do not. OLD pattern: same, except it misses `.bin/next` (both the end and the +arg forms) and matches `/opt/x/bin/nextcloud` and next-sitemap. `bin/next$` matches only the two `<end>` scripts.
- ran: `pgrep -f '('` -> rc 2 (an invalid ERE is detectable by rc, but the cleaner silences it)
- ran: `find -mmin` probe with `touch -t "$(date -v-30M …)"` at 18:46:05 -> mtime 18:16:00. `-mmin -29/-30` -> 0, `-31/-32` -> 1. With the 90-min stamp: `-89/-90` -> 0, `-91/-92` -> 1 (truncation)
- recomputed: DST fall-back 2026-10-25, TZ=Europe/Berlin, `date -r <now> -v-<n>M` + `touch -t` -> now 01:40Z: -30M stamp 0210 gives age 90 (wrong); now 02:10Z: -30M stamp 0240 gives age 90 (wrong). The -90M fixture yields age 90 or 150, so it never makes a false skip. With `touch -d "$(date -u -r <now> -v-30M +%Y-%m-%dT%H:%M:%SZ)"` -> age 30 at both instants
- mutation: `DEV_NEXT_RECENT_MINUTES=1` -> RED (1: half_hour listed) in copy scratchpad/mut/m_win1
- mutation: `DEV_NEXT_RECENT_MINUTES=120` -> RED (1: ninety not listed) in copy scratchpad/mut/m_win120
- mutation: `-mmin` -> `-mtime` -> RED (1: ninety not listed) in copy scratchpad/mut/m_mtime
- mutation: pattern `zzz-never` -> RED (6) in copy scratchpad/mut/m_never
- mutation: old `…|/bin/next` -> RED (1) in copy scratchpad/mut/m_oldbin
- mutation: `bin/next ` (end branch dropped) -> RED (1) in copy scratchpad/mut/m_spaceonly
- mutation: `next-server|` removed -> RED (1); `next-build|` removed -> RED (1); `next (build|dev|start)|` removed -> RED (2) in copies scratchpad/mut/m_noserver, m_nobuildtitle, m_nomodes
- mutation: `bin/next$` (space branch dropped) -> GREEN in copy scratchpad/mut/m_endonly
- mutation: `bin/next` (suffix dropped, over-protection) -> GREEN in copy scratchpad/mut/m_nosuffix
- mutation: `DEV_NEXT_RECENT_MINUTES=31` / `45` / `89` -> GREEN in copies scratchpad/mut/m_win31, m_win45, m_win89
- all copies removed afterwards (scratchpad `$TMPDIR/…`); the orphaned probe sleeps exited (sleep count back to baseline)
- could-not-run: real Next.js dev/build processes (to confirm the `next-server` child title in dev mode) -> starting a real `next` server was out of scope and would touch project trees; titles were simulated with own `exec -a` processes instead
