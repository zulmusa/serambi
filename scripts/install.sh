#!/usr/bin/env bash
# Install Serambi on this machine.
#
# Writes config.env, renders the launch agents, and starts the panel. It looks
# for Hermes rather than assuming where it is, refuses to guess a python, and
# never writes a path that only makes sense on someone else's machine.
#
#   ./scripts/install.sh                     interactive
#   ./scripts/install.sh --yes --port 8791   unattended (CI, scripted setup)
#   ./scripts/install.sh --no-tunnel         skip the Tailscale option entirely
set -eu

SELF=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
LA="${SERAMBI_LA_DIR:-$HOME/Library/LaunchAgents}"   # overridable for rehearsals

PORT=8791
HOST=127.0.0.1
DATA="${SERAMBI_HOME:-$HOME/.serambi}"
PREFIX="com.serambi"
VENV=""
TUNNEL=""
LAUNCHD=1
ASSUME_YES=0

while [ $# -gt 0 ]; do
  case "$1" in
    --port)       PORT="$2"; shift 2 ;;
    --host)       HOST="$2"; shift 2 ;;
    --data-dir)   DATA="$2"; shift 2 ;;
    --label)      PREFIX="$2"; shift 2 ;;
    --venv)       VENV="$2"; shift 2 ;;
    --tunnel)     TUNNEL=1; shift ;;
    --no-tunnel)  TUNNEL=0; shift ;;
    --no-launchd) LAUNCHD=0; shift ;;
    --yes|-y)     ASSUME_YES=1; shift ;;
    -h|--help)    sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

say()  { printf '%s\n' "$*"; }
die()  { printf '%s\n' "$*" >&2; exit 1; }
ask()  { # ask <prompt> <default>
  local reply
  if [ "$ASSUME_YES" = "1" ]; then printf '%s' "$2"; return; fi
  printf '%s [%s]: ' "$1" "$2" >&2
  read -r reply || true
  printf '%s' "${reply:-$2}"
}

say ""
say "Serambi — installer"
say "======================"
say ""

# ---------------------------------------------------------------- 1. Hermes
say "[1/5] Finding Hermes Agent…"
# A usable interpreter imports the bridge AND websockets. Testing both is the
# difference between "found a python" and "found a python that can work".
can_run() {
  # Viewer-only: nothing to bridge to, so any working python3 is enough.
  if [ "${SERAMBI_NO_GATEWAY:-0}" = "1" ]; then
    env -u PYTHONPATH "$1" -c "import sys" 2>/dev/null
    return $?
  fi
  env -u PYTHONPATH "$1" -c "import sys; sys.path.insert(0, '$HOME/.hermes/hermes-agent'); import websockets, hermes_cli.gateway_client" 2>/dev/null
}

if [ -z "$VENV" ]; then
  if [ -n "${SERAMBI_VENV_PY:-}" ] && [ -x "${SERAMBI_VENV_PY}" ]; then
    VENV="$SERAMBI_VENV_PY"
  else
    # Prefer an interpreter that survives a Hermes update. The per-session venvs
    # under installs/*/environments/* are garbage-collected: pinning one made the
    # panel exit 127 (no such file) the day it was collected, taking the whole
    # panel down with it.
    for p in "${SERAMBI_HOME:-$HOME/.serambi}/venv/bin/python" \
             "$HOME"/.hermes/tools/python-*/bin/python3 \
             "$HOME"/.hermes/installs/*/environments/*/venv/bin/python; do
      [ -x "$p" ] || continue
      if can_run "$p"; then VENV="$p"; break; fi
    done
  fi
fi

[ -n "$VENV" ] || die \
"  No Hermes environment found.

  Serambi is a panel FOR Hermes Agent — it drives Hermes' gateway, so Hermes
  must be installed and working first:
     https://github.com/NousResearch/hermes-agent

  If Hermes is installed somewhere unusual, pass the python that runs it:
     ./scripts/install.sh --venv /path/to/venv/bin/python"

[ -x "$VENV" ] || die "  Not executable: $VENV"
can_run "$VENV" || die \
"  That python cannot import hermes_cli.gateway_client and websockets.

     $VENV

  Pass the python from Hermes' own environment venv (not a system python,
  not the launcher shim)."
say "  ✓ $VENV"

HERMES_DB="${SERAMBI_STATE_DB:-$HOME/.hermes/state.db}"
if [ -f "$HERMES_DB" ]; then
  say "  ✓ state.db at $HERMES_DB"
else
  say "  ! no state.db at $HERMES_DB — the panel will start empty."
  say "    Set SERAMBI_STATE_DB in config.env if Hermes keeps it elsewhere."
fi

# ---------------------------------------------------------------- 2. choices
say ""
say "[2/5] Settings"
if [ "$ASSUME_YES" = "0" ]; then
  PORT=$(ask "  Port" "$PORT")
  DATA=$(ask "  Data directory (token, logs, settings)" "$DATA")
fi
say "  port      : $PORT"
say "  data dir  : $DATA"
say "  bind      : $HOST"
say "  launchd   : $([ "$LAUNCHD" = 1 ] && echo yes || echo skipped)"

mkdir -p "$DATA" "$LA"
chmod 700 "$DATA" 2>/dev/null || true

# ---------------------------------------------------------------- 3. config
say ""
say "[3/5] Writing config.env"
mkdir -p "$DATA"
CFG="${SERAMBI_CONFIG:-$DATA/config.env}"
mkdir -p "$(dirname "$CFG")"
{
  printf '# Written by scripts/install.sh on %s\n' "$(date '+%Y-%m-%d %H:%M')"
  printf '# Safe to edit; re-run install.sh to regenerate the launch agents.\n'
  printf 'SERAMBI_HOME=%s\n' "$DATA"
  printf 'SERAMBI_PORT=%s\n' "$PORT"
  printf 'SERAMBI_HOST=%s\n' "$HOST"
  printf 'SERAMBI_IDLE_EXIT_S=0\n'
  printf 'SERAMBI_VENV_PY=%s\n' "$VENV"
  printf 'SERAMBI_LABEL=%s\n' "$PREFIX"
  # Viewer-only: read transcripts, never dial a gateway. For a machine without
  # Hermes (a read-only display) and for tests that must not touch a real agent.
  [ "${SERAMBI_NO_GATEWAY:-0}" = "1" ] && printf 'SERAMBI_NO_GATEWAY=1\n' 
  [ -n "${SERAMBI_STATE_DB:-}" ] && printf 'SERAMBI_STATE_DB=%s\n' "$SERAMBI_STATE_DB"
} >"$CFG"
chmod 600 "$CFG"
say "  ✓ $CFG"

# a token is generated on first run; do not overwrite one that exists
if [ -f "$DATA/.access-token" ]; then
  say "  ✓ existing access token kept (paired devices stay paired)"
fi

# Git hooks are not cloned, so a fresh checkout has no privacy gate until this
# runs. Point the repo at .githooks so no commit can leak a path or a token.
if [ -d "$SELF/.git" ] && [ -d "$SELF/.githooks" ]; then
  git -C "$SELF" config --local core.hooksPath .githooks 2>/dev/null \
    && say "  ✓ privacy gate wired (core.hooksPath = .githooks)"
fi

# ---------------------------------------------------------------- 4. agents
say ""
say "[4/5] Service"
render() { # render <template> <destination> [extra sed args...]
  local tmpl="$1" dest="$2"; shift 2
  sed -e "s|__LABEL__|$PREFIX|g" \
      -e "s|__VENV__|$VENV|g" \
      -e "s|__APP_DIR__|$SELF|g" \
      -e "s|__DATA_DIR__|$DATA|g" \
      -e "s|__PORT__|$PORT|g" \
      -e "s|__HOST__|$HOST|g" \
      -e "s|__IDLE__|0|g" \
      "$@" "$tmpl" >"$dest"
  chmod 644 "$dest"
}

# --------------------------------------------------------------- service
# Three platforms, one behaviour: the panel must come back after a reboot.
# macOS supervises it with launchd, Linux with a systemd user unit. Anything
# else gets told how to run it by hand rather than pretending to support it.
OS=${SERAMBI_OS:-$(uname -s 2>/dev/null || echo unknown)}
DRY=${SERAMBI_DRY_RUN:-0}
run() { if [ "$DRY" = "1" ]; then say "  [dry-run] $*"; else "$@"; fi; }

case "$OS" in
Darwin)
  render "$SELF/templates/panel.plist.tmpl" "$LA/$PREFIX.panel.plist"
  say "  ✓ $PREFIX.panel.plist"

  # Without this the Mac idles off the network and the panel becomes unreachable
  # from every other device, which is the one thing a sidecar must never do.
  if [ "${SERAMBI_KEEP_AWAKE:-1}" = "1" ]; then
    render "$SELF/templates/awake.plist.tmpl" "$LA/$PREFIX.awake.plist"
    say "  ✓ $PREFIX.awake.plist (keeps the Mac awake so the panel stays reachable)"
  fi

  TS_BIN=$(command -v tailscaled 2>/dev/null || true)
  TSCLI=$(command -v tailscale 2>/dev/null || true)
  [ -z "$TS_BIN" ] && [ -x /opt/homebrew/opt/tailscale/bin/tailscaled ] && \
    TS_BIN=/opt/homebrew/opt/tailscale/bin/tailscaled
  [ -z "$TSCLI" ] && [ -x /opt/homebrew/opt/tailscale/bin/tailscale ] && \
    TSCLI=/opt/homebrew/opt/tailscale/bin/tailscale

  if [ -z "$TUNNEL" ]; then
    if [ -n "$TS_BIN" ]; then TUNNEL=$(ask "  Publish over Tailscale (remote access)?" "y"); else TUNNEL=0; fi
    case "$TUNNEL" in y|Y|yes) TUNNEL=1 ;; *) TUNNEL=0 ;; esac
  fi

  TS_STATE="$DATA/tailscale"
  TS_SOCK="$TS_STATE/tailscaled.sock"
  if [ "$TUNNEL" = "1" ]; then
    if [ -z "$TS_BIN" ]; then
      say "  ! tailscaled not installed. Install it first:"
      say "      brew install tailscale        (macOS)"
      TUNNEL=0
    else
      mkdir -p "$TS_STATE"
      render "$SELF/templates/tunnel.plist.tmpl" "$LA/$PREFIX.tunnel.plist" \
        -e "s|__TAILSCALED__|$TS_BIN|g" \
        -e "s|__TS_STATE__|$TS_STATE|g" \
        -e "s|__TS_SOCK__|$TS_SOCK|g"
      render "$SELF/templates/health.plist.tmpl" "$LA/$PREFIX.health.plist" \
        -e "s|__TAILSCALE__|$TSCLI|g" \
        -e "s|__TAILSCALED__|$TS_BIN|g" \
        -e "s|__TS_STATE__|$TS_STATE|g" \
        -e "s|__TS_SOCK__|$TS_SOCK|g" \
        -e "s|__HEALTH_PY__|/usr/bin/python3|g"
      printf 'SERAMBI_TS_SOCK=%s\nSERAMBI_TS_BIN=%s\nSERAMBI_TS_LABEL=%s.tunnel\n' \
        "$TS_SOCK" "$TSCLI" "$PREFIX" >>"$CFG"
      say "  ✓ $PREFIX.tunnel.plist"
      say "  ✓ $PREFIX.health.plist"
    fi
  fi

  if [ "$LAUNCHD" = "1" ]; then
    for f in "$LA/$PREFIX".*.plist; do
      [ -f "$f" ] || continue
      run launchctl unload "$f" 2>/dev/null || true
      run launchctl load -w "$f" 2>/dev/null || say "  ! could not load $(basename "$f")"
    done
    say "  ✓ loaded with launchd"
  fi
  ;;

Linux)
  # A user unit, not a system one: the panel must run as the same user that owns
  # the Hermes state, and a system unit would either need root or the wrong HOME.
  # SERAMBI_UNIT_DIR exists so a rehearsal can write somewhere harmless.
  UNIT_DIR="${SERAMBI_UNIT_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}"
  mkdir -p "$UNIT_DIR"
  render "$SELF/templates/panel.service.tmpl" "$UNIT_DIR/$PREFIX.panel.service"
  say "  ✓ $UNIT_DIR/$PREFIX.panel.service"

  if ! command -v systemctl >/dev/null 2>&1; then
    say "  ! no systemctl on this machine (container or non-systemd init)."
    say "    Run it by hand:  $VENV $SELF/server_gw.py"
    STARTED=0
  elif [ "$LAUNCHD" = "1" ]; then
    run systemctl --user daemon-reload || say "  ! daemon-reload failed"
    run systemctl --user enable --now "$PREFIX.panel.service" \
      || say "  ! could not start the unit — see: journalctl --user -u $PREFIX.panel"
    say "  ✓ enabled with systemd (user)"
    # Without lingering, a user service stops the moment you log out of SSH —
    # exactly when a headless box needs it most.
    if command -v loginctl >/dev/null 2>&1; then
      if ! loginctl show-user "$(id -un)" 2>/dev/null | grep -q "Linger=yes"; then
        say "  · keeping the panel alive after logout needs: loginctl enable-linger $(id -un)"
      fi
    fi
    STARTED=1
  fi

  say "  · remote access on Linux uses the system tailscale, not a private one:"
  say "      tailscale serve --bg --http=80 http://127.0.0.1:$PORT"
  ;;

*)
  say "  ! Unsupported platform: $OS"
  say "    The panel itself is plain Python and will run here:"
  say "      SERAMBI_HOME=$DATA SERAMBI_PORT=$PORT $VENV $SELF/server_gw.py"
  say "    Nothing is installed to keep it running — use your own supervisor."
  STARTED=0
  ;;
esac

# ---------------------------------------------------------------- 5. tunnel
if [ "$TUNNEL" = "1" ]; then
  say ""
  say "[5/5] Tailscale"
  TS="$TSCLI --socket=$TS_SOCK"
  sleep 3
  state=$($TS status 2>&1 | head -1 || true)
  case "$state" in
    *"Logged out"*|*"NeedsLogin"*|"")
      say "  This machine is not logged in yet. Run:"
      say ""
      say "    $TS up --accept-dns=false"
      say ""
      say "  It prints a login URL. Open it, pick any provider, and approve this"
      say "  device. Then publish the panel:"
      say ""
      say "    $TS serve --bg --http=80 http://127.0.0.1:$PORT"
      say ""
      say "  Your panel will be at http://<this-machine>.<your-tailnet>.ts.net"
      ;;
    *)
      say "  ✓ tunnel is up"
      if ! $TS serve status 2>/dev/null | grep -q "$PORT"; then
        $TS serve --bg --http=80 "http://127.0.0.1:$PORT" >/dev/null 2>&1 \
          && say "  ✓ published on port 80 of the tailnet" || say "  ! could not publish"
      else
        say "  ✓ already published"
      fi
      say "  address: http://$($TS status --json 2>/dev/null \
        | /usr/bin/python3 -c "import json,sys;print((json.load(sys.stdin).get('Self') or {}).get('DNSName','').rstrip('.'))" 2>/dev/null)"
      ;;
  esac
fi

# ---------------------------------------------------------------- summary
say ""
say "Done."
say ""
say "  start / open : $SELF/bin/serambi"
say "  LAN + pair   : $SELF/bin/serambi --lan --pair"
say "  check it     : $SELF/bin/serambi --doctor"
say "  stop         : $SELF/bin/serambi --stop"
say ""
say "Add bin/ to PATH if you want to run 'serambi' from anywhere:"
say "  export PATH=\"$SELF/bin:\$PATH\""
say ""
