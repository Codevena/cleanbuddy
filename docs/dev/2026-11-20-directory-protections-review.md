# Directory protections at b55be6e

The local controller reviewed changes to path measurement, both directory cleaners,
directory removal, locking, and the corresponding tests. The two fixed-control
cases in ScoutBuddy's five-case comparison do not call for CleanBuddy changes.
Task cleanbuddy-protection-gaps-20261120, controller Codex.

## Plan

The executing reviewer found one missed producer. System-cache paths also enter
a text format. The revised plan includes filtering at this producer and checking
the three fixed targets at dispatch. Two informational observations were adopted:
System Python 3.9 supports descriptor-safe rmtree via fchdir, and compatibility
with stale legacy locks needs an explicit test. The plan delta passed.

## First review

Payload SHA-256 `c3ebb2aac4c7c3d831c4287da87452314b27591127a9b83531db2b053bcf976a`.

- A and B, WARN. The guard in remove_directory.py compared protected roots by
  pathname. A's mocked deletion boundary observed a call for a case-equivalent
  spelling of a nested protected root. The change adds filesystem identity
  comparisons for the root and its ancestors.
- B, WARN. Moving the activity check to the top-level project dropped recent
  Git commits of an independently versioned package. Both discovery modes now
  preserve the package Git signal alongside the top-level check.
- B, INFO. Measurement originally queued the whole input before processing.
  It now reads NUL-framed chunks and dispatches at most 32 names per batch.
- A ran eleven focused checks against the first payload. Removing the newline
  filter in a disposable copy caused the intended assertion to fail.

Gate-Verdict: R1 A FAIL 0C/1W/0I, B FAIL 0C/2W/1I.

## Delta verification

Payload SHA-256 `ebc4d9c5f23d32b71ebf8ec16b448802807084895916c6c440efc9860fe78784`.
Both original warnings were resolved. A ran twelve focused checks in a fresh
copy. Independently removing the root-identity and package-Git checks caused
one assertion failure each. B reviewed the changed decisions and their callers.
Neither slot reported an open finding.

The controller ran 186 checks across 14 isolated suites, including the twelve
new checks. Twelve mutations in a copy produced the intended assertion failures
for delimiter filtering, target restrictions, Git activity, kernel lock and
descriptor-based directory removal. ShellCheck passed all modified scripts.
The full repository lint also reports an existing SC1010 warning in lib/watch.sh
on the base commit. No production cleaner was invoked during verification.

Gate-Verdict: R2 A PASS 0C/0W/0I, B PASS 0C/0W/0I.
