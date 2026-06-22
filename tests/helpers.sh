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
