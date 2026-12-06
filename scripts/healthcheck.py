#!/usr/bin/env python3
"""Restart the tunnel daemon when it is wedged.

The signature of the bad state: the daemon is running, `BackendState` is
"Running" and the node reports itself online, yet a peer that is also online has
neither `Relay` nor `CurAddr` — meaning no data path exists. A single check can
catch a normal reconnect, so the streak is persisted and only a repeat offender
triggers a restart.

Configuration comes from the environment (the launchd job sets it):
    SERAMBI_HOME      data dir, where the streak and log live
    SERAMBI_TS_SOCK   tailscaled socket
    SERAMBI_TS_BIN    tailscale CLI
    SERAMBI_TS_LABEL  launchd label to kick (optional; default kills the daemon)

Stdlib only, so it runs on the system python.
"""

import json
import os
import subprocess
import sys
import time

DATA = os.path.expanduser(os.environ.get("SERAMBI_HOME") or "~/.serambi")
SOCK = os.environ.get("SERAMBI_TS_SOCK", "")
TS = os.environ.get("SERAMBI_TS_BIN", "tailscale")
STATE = os.path.join(DATA, "tunnel.state")
LOG = os.path.join(DATA, "tunnel-health.log")

RESTART_AFTER = 2  # consecutive bad checks; launchd runs every 5 minutes


def log(msg: str) -> None:
    try:
        os.makedirs(DATA, exist_ok=True)
        with open(LOG, "a") as fh:
            fh.write(time.strftime("%Y-%m-%d %H:%M:%S ") + msg + "\n")
    except Exception:
        pass


def read_streak() -> int:
    try:
        with open(STATE) as fh:
            return int(fh.read().strip() or "0")
    except Exception:
        return 0


def write_streak(n: int) -> None:
    try:
        with open(STATE, "w") as fh:
            fh.write(str(n))
    except Exception:
        pass


def run(*args):
    cmd = [TS] + ([f"--socket={SOCK}"] if SOCK else []) + list(args)
    return subprocess.run(cmd, capture_output=True, text=True, timeout=40)


def main() -> int:
    if not os.path.exists(TS) and not subprocess.run(
            ["/usr/bin/env", "sh", "-c", f"command -v {TS}"],
            capture_output=True).returncode == 0:
        log("tailscale CLI not found; nothing to check")
        return 0

    try:
        out = run("status", "--json").stdout
        st = json.loads(out) if out.strip() else {}
    except Exception as exc:
        log(f"cannot read status: {exc}")
        return 0

    problems = []
    if st.get("BackendState") != "Running":
        problems.append(f"backend={st.get('BackendState')}")
    if not (st.get("Self") or {}).get("Online"):
        problems.append("self offline")
    for peer in (st.get("Peer") or {}).values():
        if peer.get("Online") and not (peer.get("Relay") or peer.get("CurAddr")):
            problems.append("no path to " + str(peer.get("HostName")))
    for item in (st.get("Health") or []):
        text = item.get("Text") if isinstance(item, dict) else str(item)
        if text:
            problems.append("health: " + text)

    if not problems:
        write_streak(0)
        return 0

    streak = read_streak() + 1
    write_streak(streak)
    log(f"problem {streak}/{RESTART_AFTER}: " + "; ".join(problems))

    if streak >= RESTART_AFTER:
        label = os.environ.get("SERAMBI_TS_LABEL", "")
        log("restarting the tunnel")
        if label:
            subprocess.run(["launchctl", "kickstart", "-k",
                            f"gui/{os.getuid()}/{label}"], capture_output=True)
        else:
            subprocess.run(
                ["pkill", "-f", "tailscaled --tun=userspace-networking"],
                capture_output=True)
        write_streak(0)
        time.sleep(12)
        try:
            after = json.loads(run("status", "--json").stdout or "{}")
            log("after restart: backend=" + str(after.get("BackendState"))
                + " online=" + str((after.get("Self") or {}).get("Online")))
        except Exception as exc:
            log(f"after restart: cannot read status ({exc})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
