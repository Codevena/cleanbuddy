#!/usr/bin/env bash
# Build a safe, self-contained demo workspace in /tmp so the recorded GIF shows
# Cleanbuddy doing real work WITHOUT ever touching the user's real ~/Developer.
# Creates a few fake projects (active vs. inactive) + a config that scopes
# Cleanbuddy to this fixture and disables the host-wide cleaners.
set -euo pipefail

ROOT="/tmp/cleanbuddy-demo"
CFG="/tmp/cleanbuddy-demo-cfg"
rm -rf "$ROOT" "$CFG"
mkdir -p "$ROOT" "$CFG/cleanbuddy"

_fill() { mkdir -p "$(dirname "$1")"; head -c "$2" /dev/zero > "$1" 2>/dev/null || true; }

# Two ACTIVE projects (recent commit) — node_modules must be PROTECTED (kept).
for p in awesome-saas portfolio-site; do
  _fill "$ROOT/$p/node_modules/.pkg/lib.js" 52000000
  _fill "$ROOT/$p/.next/cache/build" 28000000
  # Age the build cache: a .next changed within the last hour counts as in use and is skipped.
  find "$ROOT/$p/.next" -exec touch -t 202301010000 {} +
  ( cd "$ROOT/$p" && git init -q && git config user.email d@d && git config user.name demo \
      && echo "src" > index.js && git add . && git commit -qm "work" ) 2>/dev/null
done

# Two INACTIVE projects (old commit + old files) — these get cleaned.
for p in old-prototype abandoned-game; do
  _fill "$ROOT/$p/node_modules/.pkg/lib.js" 88000000
  _fill "$ROOT/$p/.next/cache/build" 41000000
  find "$ROOT/$p/.next" -exec touch -t 202301010000 {} +
  ( cd "$ROOT/$p" && git init -q && git config user.email d@d && git config user.name demo \
      && echo "src" > index.js && git add . \
      && GIT_AUTHOR_DATE="2023-01-01T00:00:00" GIT_COMMITTER_DATE="2023-01-01T00:00:00" git commit -qm "init" ) 2>/dev/null
  touch -t 202301010000 "$ROOT/$p/index.js"
done

# Config: scope Cleanbuddy to the fixture; disable host-wide cleaners for a clean demo.
cat > "$CFG/cleanbuddy/config" <<EOF
THRESHOLD_GB=25
INACTIVE_DAYS=30
BASE_DIR="$ROOT"
WATCH_HOUR=13
ENABLE_DEVELOPER=true
ENABLE_PNPM=false
ENABLE_CACHES=false
ENABLE_DOCKER=false
EOF
chmod 600 "$CFG/cleanbuddy/config"

echo "Demo workspace ready at $ROOT (config: $CFG)"
