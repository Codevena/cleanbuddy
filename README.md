# 🧹 Cleanbuddy

A polished Bash disk-cleanup tool for macOS: gum TUI for manual cleaning plus a launchd watcher for automatic nightly spring cleans. Only deletes throwaway data (`.next` build caches, inactive `node_modules`, pnpm store, system caches, Docker prune) — never source code, Git history, `.env`, or Docker volumes.

Supersedes the older `~/Developer/cleanup.sh` — the same cleanup logic now lives in proper modules under `lib/`, with a safe-delete guard, tests, and a daily watcher.

## Usage
```bash
./cleanbuddy.sh            # interactive menu
./cleanbuddy.sh --scan     # scan only — show what's taking space
./cleanbuddy.sh --auto     # clean all safe categories silently
./install.sh               # install bin symlink + daily watcher (launchd)
./install.sh --uninstall   # remove the watcher
```

## Safety
- Sizes via `du` (real blocks), never `ls` (sparse files like `Docker.raw`).
- Deletion only via `safe_rm` (allowlist of root paths, no `..`, never a root itself).
- Docker: manual only, `prune` **without** `--volumes`. To shrink `Docker.raw`:
  Docker Desktop → Settings → Troubleshoot → Clean/Purge data.

## Tests
```bash
bash tests/run.sh          # pure-Bash harness, no dependencies
```

## Configuration
`~/.config/cleanbuddy/config` — `THRESHOLD_GB`, `INACTIVE_DAYS`, `BASE_DIR`,
`WATCH_HOUR`, `ENABLE_*`.
