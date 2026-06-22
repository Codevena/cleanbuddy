#!/usr/bin/env bash
# Only enforce errexit when run directly, not when a test sources this file
# (the test harness deliberately runs with `set -uo pipefail`, no -e).
if [[ "${BASH_SOURCE[0]:-}" == "${0:-}" ]]; then set -euo pipefail; fi
# Resolve symlinks so the installed ~/.local/bin/cleanbuddy symlink still locates lib/.
_SRC="${BASH_SOURCE[0]:-$0}"
while [[ -L "$_SRC" ]]; do
  _D="$(cd -P "$(dirname "$_SRC")" && pwd)"; _SRC="$(readlink "$_SRC")"
  [[ "$_SRC" != /* ]] && _SRC="$_D/$_SRC"
done
ROOT="$(cd -P "$(dirname "$_SRC")" && pwd)"
LABEL="com.codevena.cleanbuddy.watch"
BIN_DIR="$HOME/.local/bin"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

# Pick a bash >= 4 explicitly. `command -v bash` alone can resolve to /bin/bash
# (3.2) depending on the caller's PATH, which would fail the entrypoint guard.
_resolve_bash() {
  local b
  for b in /opt/homebrew/bin/bash /usr/local/bin/bash "$(command -v bash 2>/dev/null)"; do
    [[ -x "$b" ]] || continue
    # shellcheck disable=SC2016  # single quotes intentional: expression runs inside $b, not the outer shell
    if "$b" -c '(( ${BASH_VERSINFO[0]:-0} >= 4 ))' 2>/dev/null; then echo "$b"; return 0; fi
  done
  return 1
}

cb_render_plist() { # label bash_path watch_script hour
  cat <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$1</string>
  <key>ProgramArguments</key>
  <array><string>$2</string><string>$3</string></array>
  <key>StartCalendarInterval</key>
  <dict><key>Hour</key><integer>$4</integer><key>Minute</key><integer>0</integer></dict>
  <key>EnvironmentVariables</key>
  <dict><key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:$HOME/Library/pnpm:/usr/bin:/bin:/usr/sbin:/sbin</string></dict>
  <key>StandardOutPath</key><string>$HOME/.config/cleanbuddy/watch.out.log</string>
  <key>StandardErrorPath</key><string>$HOME/.config/cleanbuddy/watch.err.log</string>
</dict>
</plist>
XML
}

cb_install() {
  set -euo pipefail   # explicit so direct invocation is safe regardless of how it was reached
  # shellcheck source=config.sh
  source "$ROOT/config.sh"; cb_load_config
  local bash_bin
  bash_bin="$(_resolve_bash)" || { echo "Kein bash >= 4 gefunden — bitte 'brew install bash'." >&2; exit 1; }
  mkdir -p "$BIN_DIR" "$(dirname "$PLIST")"
  chmod +x "$ROOT/cleanbuddy.sh" "$ROOT/cleanbuddy-watch.sh"
  ln -sf "$ROOT/cleanbuddy.sh" "$BIN_DIR/cleanbuddy"
  ln -sf "$ROOT/cleanbuddy-watch.sh" "$BIN_DIR/cleanbuddy-watch"
  cb_render_plist "$LABEL" "$bash_bin" "$ROOT/cleanbuddy-watch.sh" "$WATCH_HOUR" > "$PLIST"
  chmod 644 "$PLIST"
  launchctl unload -w "$PLIST" 2>/dev/null || true
  launchctl load -w "$PLIST"
  echo "Installiert. Wächter läuft täglich um ${WATCH_HOUR}:00 Uhr (Interpreter: $bash_bin)."
  case ":$PATH:" in *":$BIN_DIR:"*) : ;; *) echo "Hinweis: $BIN_DIR ist nicht im PATH — füge es in ~/.zshrc hinzu." ;; esac
}

cb_uninstall() {
  launchctl unload -w "$PLIST" 2>/dev/null || true
  rm -f "$PLIST" "$BIN_DIR/cleanbuddy" "$BIN_DIR/cleanbuddy-watch"
  echo "Deinstalliert (Config/History bleiben erhalten)."
}

case "${1:-}" in
  --source-only) : ;;
  --print-plist)
    # shellcheck source=config.sh
    source "$ROOT/config.sh"; cb_load_config
    # Mirror cb_install: resolve a real bash >= 4 and error out — NEVER fall
    # back to /bin/bash (3.2), which would yield an invalid interpreter plist.
    bash_bin="$(_resolve_bash)" || { echo "Kein bash >= 4 gefunden — bitte 'brew install bash'." >&2; exit 1; }
    cb_render_plist "$LABEL" "$bash_bin" "$ROOT/cleanbuddy-watch.sh" "$WATCH_HOUR"
    ;;
  --uninstall) cb_uninstall ;;
  "") cb_install ;;
  *) echo "Usage: install.sh [--uninstall|--print-plist]"; exit 1 ;;
esac
