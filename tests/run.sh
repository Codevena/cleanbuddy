#!/usr/bin/env bash
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail=0
for f in "$DIR"/test_*.sh; do
  printf '\n== %s ==\n' "$(basename "$f")"
  bash "$f" || fail=1
done
if [[ $fail -eq 0 ]]; then printf '\nALL PASS\n'; else printf '\nFAILURES\n'; exit 1; fi
