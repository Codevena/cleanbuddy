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

# Intervall-Variante: fünftes Argument > 0 → StartInterval statt Kalender
plist_i="$(cb_render_plist com.codevena.cleanbuddy.watch /opt/homebrew/bin/bash /tmp/cleanbuddy-watch.sh 13 3600)"
assert_contains "$plist_i" "<key>StartInterval</key><integer>3600</integer>" "interval scheduled"
assert_fail grep -q "StartCalendarInterval" <<< "$plist_i"   # kein Kalender, wenn Intervall gesetzt
plist_e="$(cb_render_plist com.codevena.cleanbuddy.watch /opt/homebrew/bin/bash /tmp/cleanbuddy-watch.sh 13 "")"
assert_contains "$plist_e" "StartCalendarInterval" "empty interval keeps calendar"
# Wrapper-Präfix: sechstes Argument wird wortweise vor Interpreter und Skript gesetzt
plist_w="$(cb_render_plist com.codevena.cleanbuddy.watch /opt/homebrew/bin/bash /tmp/cleanbuddy-watch.sh 13 3600 "/Users/x/.local/bin/hb mac-cleanbuddy-watch --")"
assert_contains "$plist_w" "<array><string>/Users/x/.local/bin/hb</string><string>mac-cleanbuddy-watch</string><string>--</string><string>/opt/homebrew/bin/bash</string><string>/tmp/cleanbuddy-watch.sh</string></array>" "wrapper prefix in ProgramArguments"
assert_contains "$plist" "<array><string>/opt/homebrew/bin/bash</string><string>/tmp/cleanbuddy-watch.sh</string></array>" "no wrapper keeps plain ProgramArguments"

# Sourcing install.sh --source-only must NOT enable errexit in the test shell
# (the top-level `set -euo pipefail` is gated to direct execution only).
case "$-" in *e*) errexit=on ;; *) errexit=off ;; esac
assert_eq "off" "$errexit" "sourcing does not leak errexit (-e) into test shell"
cb_test_summary
