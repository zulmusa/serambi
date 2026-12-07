# Reaching the panel from outside the LAN

A private mesh (Tailscale), not a public URL. The panel can read every session,
send prompts and answer approvals, so the network layer must be the gate.

## Why port forwarding is not an option here

- Home routers sit behind CGNAT often enough that there is no inbound identity
  to forward to.
- A VPN client (for example Cloudflare WARP) egresses this host's traffic, so the
  public IP belongs to the VPN provider — nothing to forward.
- A shell-driving endpoint on a forwarded port, gated only by a token over plain
  HTTP, hands the credential to anyone on the path.

## Tailscale without root

The brew CLI runs a userspace daemon; no `sudo`, no system extension, no
Mac App Store login.

```
brew install tailscale
mkdir -p ~/.ts
tailscaled --tun=userspace-networking \
    --statedir=$HOME/.ts \
    --socket=$HOME/.ts/tailscaled.sock \
    --port=41641

TS="/opt/homebrew/opt/tailscale/bin/tailscale --socket=$HOME/.ts/tailscaled.sock"
$TS up --hostname=<machine> --accept-dns=false
```

- `up` prints `https://login.tailscale.com/a/<id>` and **blocks until the account
  holder authenticates** — that step cannot be automated. Run `up` in the
  background, tail its log for the URL, and leave it running; killing it aborts
  the flow (`context canceled`) and the node never joins.
- `--accept-dns=false` keeps the Mac's resolver alone (WARP owns DNS here).
- In userspace mode there is **no TUN interface**, so this Mac cannot reach
  100.x peers or its own MagicDNS name. Verify from another tailnet device, or
  simulate the proxy with curl (below) — do not conclude the tunnel is broken.

## Publishing the panel

```
$TS serve --bg --http=80 http://127.0.0.1:8791
$TS serve status
```

Yields `http://<host>.<tailnet>.ts.net`, reachable by tailnet devices only: no
public hostname, no inbound port, no certificate to manage (WireGuard encrypts
the link end to end). `--https=443` additionally requires HTTPS certificates to
be enabled in the tailnet admin console. The serve config lives in the state
dir and survives daemon restarts.

## The security rule: a proxy is not localhost

`tailscale serve` — like any reverse proxy — connects to the app **from
127.0.0.1**. If the panel trusts its socket address, every tailnet device is
exempt from the token gate, so one weak or shared tailnet member owns a shell on
the Mac.

```python
def _is_local(self):
    if self.headers.get("X-Forwarded-For"):
        return False          # forwarded => remote, whatever the socket says
    ...socket-address check...
```

Verify with a simulated proxy hop instead of waiting for the tablet:

```
curl -o /dev/null -w '%{http_code}\n' -H 'X-Forwarded-For: 203.0.113.9' \
     http://127.0.0.1:8791/api/sessions                      # 401
curl -o /dev/null -w '%{http_code}\n' -H 'X-Forwarded-For: 203.0.113.9' \
     -H "Cookie: awang_token=$(cat ~/.hermes/chat-ui/.access-token)" \
     http://127.0.0.1:8791/api/sessions                      # 200
```

Keep `/api/health` outside that gate — the native shell probes it and cannot
tell 401 from "server asleep".

## Persistence without root

Two launch agents, both loaded at next login (`launchctl bootstrap` is blocked
from inside the gateway):

- `com.serambi.tailscaled.plist` — the same `tailscaled` arguments, `RunAtLoad`
  + `KeepAlive`. The serve config lives in the state dir, so the published name
  returns with the daemon.
- `com.serambi.panel.plist` — the **panel**, and this is where a working
  setup quietly dies on reboot. It must run `server_gw.py` on the Hermes venv
  python with `CHAT_UI_HOST=0.0.0.0` and **`SERAMBI_IDLE_EXIT_S=0`**. A leftover
  plist pointing at the retired `server.py` starts nothing useful, and an idle
  reaper kills the tunnel's upstream minutes after the tablet disconnects —
  which the user experiences as "it worked yesterday, now it can't connect"
  with no way to restart it remotely.
- Both fire **at login, not at boot**: an unattended Mac at the login screen
  serves neither, so "works anywhere" is really "works while logged in and
  awake".
- Sleep, not shutdown, is the usual culprit behind a dead tailnet: check
  `pmset -g` and `pmset -g assertions` — a third-party `caffeinate` may be the
  only thing keeping the Mac up.

## A stalled tunnel: the state that reports healthy

The daemon can be alive, `BackendState: Running`, `Self.Online: true`, and hold
**no path to any peer**. Nothing is down, nothing logs, and the remote app only
says it cannot reach the server. Observed holding for hours overnight and clear
only when a manual `netcheck` forced a rebind.

The signature lives in the peer objects, not the process:

```
$TS status --json | python3 -c "
import json,sys
d=json.load(sys.stdin)
print('backend', d.get('BackendState'), 'online', (d.get('Self') or {}).get('Online'))
for p in (d.get('Peer') or {}).values():
    print(p.get('HostName'), 'online', p.get('Online'),
          'relay', repr(p.get('Relay')), 'cur', repr(p.get('CurAddr')))
"
```

A peer with `Online: true` and empty `Relay` **and** empty `CurAddr` cannot be
reached. That is the fault, and a process check stays green throughout it.

Confirm the path with `tailscale ping <peer>` — it prints each route it tries
(`via DERP(sin) …`, then `via <ip>:<port>` when it can go direct). Working output
is a `pong` line; a stalled daemon answers nothing at all.

### Self-repair

`~/Library/LaunchAgents/com.serambi.tailshealth.plist` runs
`~/.hermes/scripts/tailscale_health.py` every 300 s. It flags a backend that is
not `Running`, an offline self, or any online peer with no path; persists a
strike counter in `~/.ts/health.state`; and after **two consecutive strikes**
restarts the daemon (`pkill -f 'tailscaled --tun=userspace-networking'`, which
`KeepAlive` immediately replaces). Logs to `~/.ts/health.log`, silent when
healthy.

Two strikes, not one: an ordinary Wi-Fi change looks identical for a few
seconds, and a watchdog that fires on the first miss converts a blip into a
connection reset.

**Verify the repair by running it**, never by reading the script:

```
pkill -f "tailscaled --tun=userspace-networking"; sleep 14
$TS status --json      # backend Running, online true, SAME 100.x address
$TS serve status       # rule still published
```

The same IP is the point — a node that rejoins under its own name is invisible
to the tablet, so a watchdog restart costs the user nothing. Worst case is now
about 10 minutes of a dead path instead of hours.

## The root daemon failed to authenticate here — retest before repeating that

`sudo brew services start tailscale` yielded a root `tailscaled` that started but
never became usable: `BackendState` stayed `NeedsLogin`, and both `tailscale up`
and `tailscale login` **hung with no `AuthURL` ever printed**, while the
identical commands against the userspace socket returned a login URL at once.
The likely cause is WARP intercepting the root daemon's egress — a quirk seen
with other services on the same host — and `*.tailscale.com` is now excluded from
WARP's tunnel, so that cause may already be gone. **Retest once before telling the user
it cannot work**; the only thing root buys is a possible direct route, worth
roughly 30–60 ms on a chat panel.

If you attempt it anyway, in this order:

1. Start the newcomer with **`--port=0`** (or any free port). Both default to
   UDP 41641 and the second one to start cannot port-map — check with
   `lsof -nP -iUDP:41641`.
2. Confirm the replacement is **online with an IP** (`tailscale status`), then
   publish with `serve`, and only then retire the old node.
3. **Never log out the working node before the replacement has authenticated.**
   Doing it first leaves the user with no path at all and forces a fresh login
   click; if the newcomer then fails to emit an `AuthURL`, there is nothing to
   fall back to. Recovery is: restart the userspace daemon, run `up`, and hand
   over the new login link.
4. Logging out frees the hostname — skip that and the returning node becomes
   `<host>-1`, so the client's saved address silently stops resolving.

## Observed deployment (this tailnet)

- Node: `<machine>` → `<machine>.<tailnet>.ts.net`, `100.x.y.z`.
- Tablet: an Android device → `100.x.y.w`, appears under that address in
  `tailscale status`.
- Path is **DERP-relayed** (`Relay: sin`) when the two devices are on different
  networks: userspace mode has no inbound mapping, so there is nothing for the
  peers to hole-punch through. This is not a fault — traffic is still WireGuard
  end-to-end, so the relay sees only metadata (who/when/volume), never content.
  It costs latency only.
- On the **same LAN** `tailscale ping` can still go direct
  (`pong … via 192.168.x.y:<port>`) because the peer's local address needs no
  mapping. A LAN direct path is not evidence that the WAN path stopped using
  the relay — read the route in the `pong` line, per network, before claiming
  either.
- A direct WAN path needs the root daemon plus router port mapping
  (UPnP/NAT-PMP); offer it as an optimisation, do not present the relay as
  broken.
- Confirm the path rather than assuming it: `tailscale status --json` and read
  the peer's `Online`, `CurAddr` (empty means relayed), `Relay`, `RxBytes`/
  `TxBytes`. Moving counters prove real bidirectional traffic.

## WARP coexistence

WARP runs `WarpWithDnsOverHttps` with the **MASQUE** protocol here. It is not a
full packet tunnel and the default route stays on the router, so it coexists —
but MASQUE blocks the UDP Tailscale wants for STUN and direct paths, so the
tailnet rides the TCP/443 relay and nothing else.

Keep Tailscale's own hosts out of WARP's tunnel so the control plane and relays
are never in its path:

```
warp-cli tunnel host add "*.tailscale.com"
warp-cli tunnel host add controlplane.tailscale.com
warp-cli tunnel host add login.tailscale.com
warp-cli tunnel host add derp3e.tailscale.com    # use the hostnames derp-map names
warp-cli tunnel host list                         # confirm registration
warp-cli disconnect && warp-cli connect           # apply
```

- **There is no `warp-cli reconnect`** — it fails with `unrecognized
  subcommand`. Apply a split-tunnel change with `disconnect` then `connect`.
- The tailnet's own range (`100.64.0.0/10`) is already excluded by default;
  these are host exclusions for the control plane and DERP, which are ordinary
  public names and were being intercepted.
- This is hygiene, not a performance fix: it did **not** restore UDP or move the
  path off the relay. Never promise a direct connection on the strength of it.
- If the tunnel will not establish at all, switch WARP to DNS-only for the
  session — do not uninstall it if other software on the host depends on it.

## Client side

- Point the Android shell at `<host>.<tailnet>.ts.net`; `normalise()` supplies
  `http://` and the trailing slash, so the bare hostname is enough.
- Prefer the tailnet address for **both** LAN and WAN: it works at home too, so
  the user never has to hold two addresses in their head.
- The tablet's Tailscale app must be connected, or the name does not resolve.
- Pair once; the stored token then works over LAN and tailnet alike.
