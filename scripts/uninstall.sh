#!/usr/bin/env bash
# Remove Serambi from this machine. Data is kept unless --purge is given.
set -eu
SELF=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CONFIG="${SERAMBI_CONFIG:-$SELF/config.env}"
# shellcheck disable=SC1090
[ -f "$CONFIG" ] && . "$CONFIG"
DATA="${SERAMBI_HOME:-$HOME/.serambi}"
LA="$HOME/Library/LaunchAgents"
PURGE=0
for a in "$@"; do case "$a" in --purge) PURGE=1 ;; esac; done

for f in "$LA"/*.panel.plist "$LA"/*.tunnel.plist "$LA"/*.health.plist "$LA"/*.awake.plist; do
  [ -f "$f" ] || continue
  case "$f" in
    *com.serambi*|*com.test.*|*awang*) launchctl unload "$f" 2>/dev/null || true
      rm -f "$f"; echo "removed $(basename "$f")" ;;
  esac
done

p=$(lsof -nP -iTCP:"${SERAMBI_PORT:-8791}" -sTCP:LISTEN -t 2>/dev/null | head -1 || true)
[ -n "$p" ] && kill "$p" 2>/dev/null && echo "stopped the panel"

rm -f "$CONFIG"
if [ "$PURGE" = "1" ]; then
  rm -rf "$DATA"
  echo "removed data dir $DATA"
else
  echo "kept data dir $DATA (use --purge to delete)"
fi
