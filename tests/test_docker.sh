#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/helpers.sh
source "$DIR/helpers.sh"
# shellcheck source=lib/cleaners/docker.sh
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
# shellcheck disable=SC2119
freed="$(docker_clean)"
assert_eq "$freed" "1572864" "1.5GB reclaimed -> 1572864 KB (unit converted)"
assert_fail docker_clean --volumes            # explicit refusal

export DOCKER_STUB_MODE=down
assert_fail docker_daemon_ready
# shellcheck disable=SC2119
assert_eq "$(docker_clean)" "0" "daemon down -> 0 freed"
cb_test_summary
