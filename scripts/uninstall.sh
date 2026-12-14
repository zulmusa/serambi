#!/usr/bin/env bash
# Remove Serambi from this machine. Data is kept unless --purge is given.
set -eu
SELF=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# Config lives with the data dir now; the repo copy is accepted only as a legacy
# fallback, so uninstalling never depends on which one happened to be written.
_LIVE_CFG="${SERAMBI_HOME:-$HOME/.serambi}/config.env"
CONFIG="${SERAMBI_CONFIG:-}"
[ -z "$CONFIG" ] && [ -f "$_LIVE_CFG" ] && CONFIG="$_LIVE_CFG"
[ -z "$CONFIG" ] && [ -f "$SELF/config.env" ] && CONFIG="$SELF/config.env"
# shellcheck disable=SC1090
[ -n "$CONFIG" ] && [ -f "$CONFIG" ] && . "$CONFIG"

DATA="${SERAMBI_HOME:-$HOME/.serambi}"
PREFIX="${SERAMBI_LABEL:-com.serambi}"
PORT="${SERAMBI_PORT:-8791}"
OS=${SERAMBI_OS:-$(uname -s 2>/dev/null || echo unknown)}
PURGE=0
DRY=${SERAMBI_DRY_RUN:-0}
for a in "$@"; do case "$a" in --purge) PURGE=1 ;; esac; done
run() { if [ "$DRY" = "1" ]; then echo "  [dry-run] $*"; else "$@"; fi; }

# ---------------------------------------------------------------- macOS
# Gated on the OS: without this guard an uninstall rehearsal elsewhere happily
# deleted the live agents on the machine running the test.
if [ "$OS" = "Darwin" ]; then
  LA="${SERAMBI_LA_DIR:-$HOME/Library/LaunchAgents}"
  for f in "$LA"/*.panel.plist "$LA"/*.tunnel.plist "$LA"/*.health.plist "$LA"/*.awake.plist; do
    [ -f "$f" ] || continue
    case "$f" in
      *com.serambi*|*com.test.*|*awang*) run launchctl unload "$f" 2>/dev/null || true
        run rm -f "$f"; echo "removed $(basename "$f")" ;;
    esac
  done
fi

# ---------------------------------------------------------------- Linux
if [ "$OS" = "Linux" ]; then
  UNIT_DIR="${SERAMBI_UNIT_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}"
  UNIT="$UNIT_DIR/$PREFIX.panel.service"
  if [ -f "$UNIT" ]; then
    # Only remove it if this really is ours, not a same-named stranger.
    if grep -q "server_gw.py" "$UNIT" 2>/dev/null; then
      if command -v systemctl >/dev/null 2>&1; then
        run systemctl --user disable --now "$PREFIX.panel.service" 2>/dev/null || true
        run systemctl --user daemon-reload 2>/dev/null || true
      fi
      run rm -f "$UNIT"
      echo "removed $PREFIX.panel.service"
    else
      echo "left $UNIT alone (it does not look like ours)"
    fi
  fi
fi

# ---------------------------------------------------------------- the process
pid=""
if command -v lsof >/dev/null 2>&1; then
  pid=$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1 || true)
elif command -v ss >/dev/null 2>&1; then
  pid=$(ss -ltnp "sport = :$PORT" 2>/dev/null | grep -oE "pid=[0-9]+" | head -1 | cut -d= -f2 || true)
elif command -v fuser >/dev/null 2>&1; then
  pid=$(fuser -n tcp "$PORT" 2>/dev/null | tr -s " " "\n" | head -1 || true)
fi
[ -n "${pid:-}" ] && run kill "$pid" 2>/dev/null && echo "stopped the panel"

run rm -f "$CONFIG"
if [ "$PURGE" = "1" ]; then
  run rm -rf "$DATA"
  echo "removed data dir $DATA"
else
  echo "kept data dir $DATA (use --purge to delete)"
fi
