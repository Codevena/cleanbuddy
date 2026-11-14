# Developer cleaner: pass `-b -w` to `lsof` so stale network mounts cannot block `.next` scans

Date: 2026-11-14. Base: `master` `f81374d`. Branch `fix/lsof-nonblocking`, in its own worktree.
Decided by the maintainer on 2026-11-14: pass `-b -w` to `lsof` in `_dev_running_next_dirs`, keep
silent skipping of in-use `.next` directories in the TUI, and keep the 20-hour watcher cooldown
unchanged.

## Problem

In `lib/cleaners/developer.sh:_dev_running_next_dirs`, each matched `next` PID is inspected with:

```bash
lsof -a -p "$pid" -d cwd -Fn 2>/dev/null
```

Even when restricted to `-p "$pid" -d cwd`, macOS `/usr/sbin/lsof` without `-b` calls `stat()` and
`readlink()` on every entry of the kernel mount table before reporting the process working directory.
Measured on macOS with an isolated `sleep` probe process and `lsof -b -a -p <PID> -d cwd -Fn`
(without `-w`, so `lsof` prints every avoided kernel operation on stderr): `lsof` enumerates and
stats every mounted filesystem, including all mounted `smbfs` network shares. When the machine is
away from the network and an SMB mount is stale/unreachable, each `lsof` invocation blocks until
the kernel mount timeout.

With `-b -w` (`-b` avoids kernel blocks on `stat()`/`readlink()`, `-w` suppresses the resulting
warning spam even before `2>/dev/null`), `/usr/sbin/lsof -b -w -a -p "$pid" -d cwd -Fn` returns the
exact same physical `cwd` (`n/private/var/folders/...` for a symlinked `$TMPDIR` directory and
`n/Users/...` for a home path, exit code 0) without touching mounted filesystems, reducing median
per-call time from ~3.7 ms (max ~23.8 ms with 5 active SMB mounts) to ~1.9 ms.

## Change

1. **`lib/cleaners/developer.sh` (`_dev_running_next_dirs` and comment):**
   Change `lsof -a -p "$pid" -d cwd -Fn` to `lsof -b -w -a -p "$pid" -d cwd -Fn` and note in the
   comment above `_dev_running_next_dirs` (and in `docs/superpowers/plans/2026-11-12-next-active-guard.md`
   remains historical record, untouched) why `-b -w` is passed.
2. **`tests/stubs/lsof`:**
   Require the exact argument list `-b -w -a -p <PID> -d cwd -Fn` (`$# -ne 8`, `want="$5"`). A call
   without `-b -w` exits 2 (`stub: unexpected args`).

Everything else stays untouched.

## Test first (`tests/test_developer.sh` + `tests/stubs/lsof`)

- Update `tests/stubs/lsof` first so it only accepts `-b -w -a -p <PID> -d cwd -Fn`.
- In `tests/test_developer.sh`, the existing `real_running_dirs` assertions (lines 179–181:
  `real: one match -> its cwd` and `real: first PID vanished, second live -> second cwd, rc 0`)
  guard the `lsof` invocation:
  - **Guarded quantity WITHOUT the change in `lib/cleaners/developer.sh`:** `lsof` is called without
    `-b -w`, the stub exits 2, and `real_running_dirs "111" "111 /some/proj"` returns `0:` instead
    of `0:/some/proj` (2 RED assertions in `tests/test_developer.sh`).
  - **Guarded quantity WITH the change in `lib/cleaners/developer.sh`:** `lsof` is called with
    `-b -w`, the stub exits 0 and prints the cwd, and `real_running_dirs` returns `0:/some/proj`
    and `0:/live/proj` (all 51 checks in `tests/test_developer.sh` GREEN).
- Also add one direct stub contract assertion in `tests/test_developer.sh` verifying that calling
  `env LSOF_STUB_CWDS="111 /p" "$DIR/stubs/lsof" -a -p 111 -d cwd -Fn` (without `-b -w`) fails
  (non-zero exit), while `env LSOF_STUB_CWDS="111 /p" "$DIR/stubs/lsof" -b -w -a -p 111 -d cwd -Fn`
  succeeds (53 checks total: 1 RED without the stub update, 2 RED without the `developer.sh` update).

## Gates

- `bash tests/test_developer.sh` (RC 0, 53 checks, 0 failures)
- `bash tests/run.sh` (RC 0, ALL PASS)
- `shellcheck -x lib/cleaners/developer.sh tests/test_developer.sh tests/stubs/lsof` (RC 0)
- Check that no local paths, private project names, hostnames, IPs or credential references appear
  in any file of the change (public repository).

## Going live

`master` is the live working tree of `com.codevena.cleanbuddy.watch`. Commit locally on the worktree
branch, run DoD, and ask the maintainer before merging into `master` and pushing.

## Rollback

Revert the commit on `master`.

## Plan gate

Reviewer: executing reviewer subagent.

### Round 1 — PASS 0/0/1

No findings at CRITICAL or WARN. Reviewer verified the baseline (`f81374d`, 51 checks, 0 failures),
recomputed `/usr/sbin/lsof -b -w -a -p $$ -d cwd -Fn` against `/usr/sbin/lsof -a -p $$ -d cwd -Fn`
in `$TMPDIR` (identical physical `cwd` output, RC 0; `-b` without `-w` emits 64 avoided kernel
operations on stderr), confirmed `$# -ne 8` and `want="$5"`, and verified the 2 RED / 53 GREEN
check counts.

Gate-Verdict: plan R1 A PASS 0/0/1

