<div align="center">

# 🧹 Cleanbuddy

**A safe, fast disk-cleanup tool for macOS developers.**
Reclaim gigabytes of regenerable junk — never your real work.

![Cleanbuddy demo](demo/cleanbuddy.gif)

![shell](https://img.shields.io/badge/shell-bash-121011?logo=gnubash&logoColor=white)
![platform](https://img.shields.io/badge/platform-macOS-000000?logo=apple&logoColor=white)
![tests](https://img.shields.io/badge/tests-130%20passing-brightgreen)
![shellcheck](https://img.shields.io/badge/shellcheck-clean-brightgreen)
![license](https://img.shields.io/badge/license-MIT-blue)

</div>

## Why

Your Mac fills up with `.next` build caches, bloated `node_modules`, a sprawling
`Docker.raw`, a fat pnpm store, and system caches. Cleanbuddy clears all of it —
**safely**. It only ever deletes data that **regenerates**, and it **never touches**
your source code, git history, `.env` files, the `node_modules` of projects you're
actively working on, or your Docker volumes.

The worst thing that can ever happen: a slightly slower next build, or one
`pnpm install` for a project you hadn't touched in a month.

## Features

- 🎛️ **Beautiful TUI** powered by [gum](https://github.com/charmbracelet/gum) — color-coded by risk, live progress, a real disk gauge.
- 🤖 **Automatic spring clean** — a `launchd` watcher checks your free space daily and quietly clears the safe stuff when you're running low, then pings you a macOS notification.
- 🛡️ **Directory protection** — the developer and system-cache cleaners enforce their target lists and remove directories through `safe_rm`. Docker cleanup requires manual confirmation.
- ⚡ **Fast** — parallel scanning; sizes measured with `du` (real blocks), never `ls` (a sparse `Docker.raw` lies: 460 GB apparent, ~60 GB real).
- 🧪 **Solid** — 130 tests via a dependency-free pure-bash harness, shellcheck-clean.

## Install

```bash
git clone https://github.com/Codevena/cleanbuddy.git ~/tools/cleanbuddy
cd ~/tools/cleanbuddy
brew install gum bash       # gum = the TUI; bash ≥ 4 (macOS ships 3.2)
./install.sh                # symlinks `cleanbuddy` + installs the daily watcher
```

Requirements: **macOS**, **bash ≥ 4** (`brew install bash`), **gum**, and **Python 3.8+** on the watcher's PATH (used for directory measurement, locking and guarded removal). `jq` is used by the optional Docker cleaner.

## Usage

```bash
cleanbuddy                  # interactive menu
cleanbuddy --scan           # just show what's eating space (read-only)
cleanbuddy --auto           # clean the safe categories, non-interactively
cleanbuddy uninstall        # remove the watcher + symlinks (keeps your config)
```

Menu: **Spring Clean · Select · Scan only · Docker · History · Settings · Quit.**
Every destructive action shows a preview and asks before deleting.

## What it cleans

| Category | What | Safety |
|---|---|---|
| `.next` caches | Next.js build output | ✅ safe — regenerates on next build; skipped while in use (changed within the last hour, or a running `next` process in the project) |
| inactive `node_modules` | projects untouched > `INACTIVE_DAYS` | ✅ safe — `pnpm install` restores them |
| pnpm store | orphaned packages | ✅ safe — `pnpm store prune` |
| system caches | ms-playwright, trivy, Xcode DerivedData | ✅ safe — regenerate on demand |
| Docker | `system prune` (manual only, **never** `--volumes`) | 🔶 guarded — extra confirm, your volumes/DB stay |

**Active projects are protected.** A project counts as *active* if its newest git
commit **or** its newest working-tree file is more recent than `INACTIVE_DAYS` — so
anything you've touched (even uncommitted) keeps its `node_modules`.

## Safety model

- **Guarded directory removal.** CleanBuddy opens the parent beneath a configured
  root using directory descriptors. Links below that root, paths containing
  `..`, and the roots themselves are refused. Project and cache candidates
  containing tabs or newlines are skipped before the preview is assembled.
  The configured roots and their ancestors must be controlled by the user or
  the operating system. A configured root may use a macOS path alias.
- **Exclusive cleanup.** Manual and watcher runs share a kernel lock while
  acquiring and releasing the legacy PID lock and running the cleanup. Finish
  any older running version before switching to this version.
- **`du`, never `ls`** for sizing, so sparse files like `Docker.raw` report their
  real on-disk usage.
- **The watcher only ever touches the safe categories.** Docker is never cleaned
  automatically; it requires the menu, an extra red confirm, and never passes
  `--volumes`.

## Configuration

`~/.config/cleanbuddy/config` (or edit it interactively via the **Settings** menu):

```sh
THRESHOLD_GB=25            # watcher auto-cleans when free space drops below this
INACTIVE_DAYS=30           # a project untouched this long counts as inactive
BASE_DIR="$HOME/Developer" # where your projects live
WATCH_HOUR=13              # daily watcher time, 0–23 (re-run ./install.sh after changing)
ENABLE_DEVELOPER=true      # .next + node_modules
ENABLE_PNPM=true
ENABLE_CACHES=true
ENABLE_DOCKER=true
```

## How the watcher works

`./install.sh` installs a `launchd` LaunchAgent (`com.codevena.cleanbuddy.watch`)
that runs daily at `WATCH_HOUR`. If free space is below `THRESHOLD_GB` it cleans the
safe categories and sends a notification — otherwise it does nothing. Logs land in
`~/.config/cleanbuddy/`.

## Development

```bash
bash tests/run.sh                       # 130 checks, pure-bash, zero deps
shellcheck -x cleanbuddy*.sh lib/*.sh lib/cleaners/*.sh
vhs demo/cleanbuddy.tape                # re-record the demo GIF (drives a /tmp fixture)
```

Architecture: small single-responsibility modules under `lib/`, a uniform cleaner
contract (`<name>_scan` → candidate lines, `<name>_clean` → frees + reports), one
orchestrator, one watcher. Design notes live in `docs/superpowers/`.

## Disclaimer

Cleanbuddy deletes files. It is built to be safe and is well-tested, but **use it at
your own risk** — review the preview (or `cleanbuddy --scan`) before you confirm.

## License

MIT © 2026 [Markus Wiesecke / Codevena](https://github.com/Codevena)
