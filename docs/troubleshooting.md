# Troubleshooting

Symptom → cause → fix, in the order the failures actually happen. Each section
says how to *prove* which layer is at fault before you change anything; guessing
is what turns one evening into three.

Replace `<machine>`, `<tailnet>` and `<host>` with your own names. No real
addresses appear in this document on purpose.

---

## The app opens blank, or sits on "loading" forever

Two different faults, and the panel log separates them in one line.

```bash
tail -f "$SERAMBI_HOME/panel.err.log"
```

| Log shows | Meaning |
|---|---|
| `GET / 200`, then **no** `/api/sessions` | The HTML arrived and the page's script threw **before boot**. A JavaScript fault — not CSS, not the network. |
| `GET / 200` followed by `/api/sessions`, `/api/open` | The app booted; the blank is rendering (height, a collapsed container). |
| `GET / 200` **repeated**, still no `/api/sessions` | The browser is retrying a body that stalled mid-transfer — see below. |
| **no** `GET /` at all | It never arrived. Go to "can't reach" below. |

### A body that stalls instead of failing

If a small page loads (`/api/health`, the ~1 KB lock page) and a large one never
finishes, on every retry, the discriminator is **size** — not latency, not a
proxy bug. Packets larger than the path allows are being dropped with no ICMP to
say so: a PMTU blackhole.

Measure both ends before touching anything:

```bash
ifconfig utun4 | grep mtu              # the interface this host egresses on
route -n get <peer-ip> | grep interface # which interface carries the peer
grep "now using" "$HOME/.ts/tailscaled.err.log" | tail -3  # what Tailscale negotiated
```

When the egress MTU is **smaller** than what Tailscale frames at, every
full-size packet dies and only small responses survive. Two knobs, set in the
launchd plist's `EnvironmentVariables` and applied with a full
`launchctl unload` + `load` (a `kickstart -k` will **not** pick them up):

| Variable | Effect |
|---|---|
| `TS_DEBUG_MTU=1200` | caps the netstack framing size |
| `TS_DEBUG_ALWAYS_USE_DERP=1` | forces the TCP relay, bypassing the direct UDP path |

The relay is the load-bearing part: it moves traffic onto TCP, which sidesteps
the UDP blackhole entirely. It costs latency — say so rather than presenting it
as free.

---

## Can't reach it at all

### Prove the panel first, from the Mac

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8791/api/health
```

`200` proves the server runs. It does **not** prove the device can reach it.

### Do not test your own tailnet from the host

With `--tun=userspace-networking` the host has **no route to its own tailnet
address**. Both of these fail while every remote peer is fine:

```bash
curl http://<self-tailnet-ip>/api/health          # hangs
dscacheutil -q host -a name <machine>.<tailnet>.ts.net   # no answer
```

That is expected. Test the daemon instead:

```bash
TS="$HOME/.ts/tailscaled.sock"
tailscale --socket "$TS" serve status          # is the handler there?
tailscale --socket "$TS" ping <peer-ip>        # "pong …" per route
tailscale --socket "$TS" dns query <machine>.<tailnet>.ts.net   # MagicDNS answer
```

### `InEngine=False` — ping works and nothing else does

`tailscale ping` reaches the peer but the device loads nothing, and the panel
log shows **no request from its address at all**. Compare the peers:

```bash
tailscale --socket "$TS" status --json | python3 -c "
import json,sys
for p in json.load(sys.stdin)['Peer'].values():
    print(p['HostName'], 'InEngine=', p.get('InEngine'),
          'rx=', p.get('RxBytes'), 'tx=', p.get('TxBytes'))"
```

- `InEngine=True`, rx/tx climbing → the data path exists; go back to the stall
  section.
- **`InEngine=False`, rx=tx=0, never handshaked** → the peer is in the network map
  and reachable by disco, but **no WireGuard data path was ever built**. Nothing
  on the Mac can fix this, and a successful `ping` is not evidence the tunnel
  works — it proves only that disco reached the node.

The fix is client-side: **toggle Tailscale off, wait a few seconds, toggle it
back on** (log out and in if that fails). Confirm by re-reading `InEngine` and
watching `RxBytes`/`TxBytes` become non-zero. A device can sit in this state
indefinitely while its own UI says "Connected".

### Three addresses, three failure modes

| Address | Needs | Fails when |
|---|---|---|
| `<machine>.<tailnet>.ts.net` | **MagicDNS on the client device** | DNS toggle off → looks identical to a dead server |
| `<tailnet-ip>` (100.x) | client on the tailnet | daemon wedged, or peer offline |
| `<lan-ip>:<port>` | same subnet, firewall admits the interpreter | cross-network, or the firewall blocks |

A panel published with `tailscale serve --http` is reachable **by name only** —
the handler is keyed on the hostname, so a raw `100.x` request carries the wrong
`Host`, matches no handler, and answers **404**. A 404 is an HTTP answer, not a
timeout, so it localises the fault: something served that request. Check the
panel's own log for the path — no entry means the answer came from outside it.

### Publish an IP-reachable port to isolate DNS

`tailscale serve --bg --tcp=<port> tcp://127.0.0.1:8791` exposes the panel on the
tailnet **IP**, which needs no name resolution. If that loads and the `.ts.net`
name does not, the fault is name resolution on the client.

**It bypasses the token gate** — the forwarded connection arrives from
`127.0.0.1`, and loopback is trusted. Treat it as a test fixture, never a fix,
and remove it the moment it answers its question:

```bash
tailscale serve --bg --tcp=<port> off
```

---

## The pairing code is rejected

- Codes are **single use** and expire in 30 minutes (`SERAMBI_PAIR_TTL`). After
  several failed attempts the code is likely burnt, not wrong.
- **A restart voids nothing** — codes live in `$SERAMBI_HOME/pair.json`, so they
  survive a restart, but a *new* mint is still the fastest way forward.
- **A lockout refuses every attempt, including a correct one.** After a handful of
  wrong tries the panel answers `429 too many attempts` for an escalating period.
  That is a state, not a typo: wait it out or restart the panel.
- Read `pair try` lines in the log (masked code plus client) before asking anyone
  to retype anything. `bad` on a code you just minted is a state bug.
- **Mint only from the Mac.** `/api/pair` is loopback-only by design and answers
  403 from anywhere else.

---

## The setup screen will not appear

The address screen is reachable three ways:

- **Settings (gear) → Network address…** in the panel's top bar.
- **Back** when you are at the top of the chat (nowhere left to go back to).
- Automatically, after 3 failed load attempts, showing `Can't reach <address>`.

If none of them work, you are running an older APK than you think — the gear menu
and the back route are recent. Check the version in **Settings → Apps → Serambi**
against the release you meant to install. Byte size proves nothing (builds of
genuinely different code have come out at exactly the same size); compare the
version and the SHA-256.

Switching an already-paired device between LAN and the tailnet needs **no
re-pairing**: the token is stored once, not per address. Leave the code field
blank and tap **Retry**.

---

## Long-press does not let you copy text

Fixed in shell 1.6. A long-press used to open the setup screen, which fought text
selection. If copying a message throws a setup page at you, the app is older than
1.6 — update.

---

## The Mac went to sleep and the panel is unreachable

A sleeping Mac drops off the network, and the tunnel reports itself healthy the
whole time. `./scripts/install.sh --tunnel` installs a keep-awake agent for
exactly this reason. Verify it is loaded:

```bash
launchctl list | grep -i awake
```

---

## Everything looks configured and nothing works

Run the checks that actually prove state, not the ones that look reassuring:

```bash
serambi --doctor                     # panel + tunnel self-check
tail -5 "$SERAMBI_HOME/panel.err.log" # real requests, with client and Host
tailscale --socket "$HOME/.ts/tailscaled.sock" serve status
```

The log records the client address **and** the `Host` for every request, so a
line tells you which entry point a device actually used — the name, a specific
port, or the LAN IP. Without that field, "the tablet works" is a guess: a panel
published several ways at once produces identical-looking log lines.

---

## Reporting a problem

Include, with anything machine-specific redacted:

- Serambi version (panel build stamp from `/api/health`, plus the app version).
- Which address you used, with your tailnet name replaced by `<tailnet>`.
- The relevant `panel.err.log` lines — the client and `Host` fields matter.
- `tailscale status --json` for the affected peer, `InEngine` and rx/tx included.
