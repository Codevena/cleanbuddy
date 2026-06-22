#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"
ROOT="$(cd "$DIR/.." && pwd)"
# shellcheck source=install.sh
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

# Sourcing install.sh --source-only must NOT enable errexit in the test shell
# (the top-level `set -euo pipefail` is gated to direct execution only).
case "$-" in *e*) errexit=on ;; *) errexit=off ;; esac
assert_eq "off" "$errexit" "sourcing does not leak errexit (-e) into test shell"
cb_test_summary
