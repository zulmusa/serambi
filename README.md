# Serambi

<img src="docs/img/panel-tablet.png" width="290" align="right" alt="Serambi running on a tablet">

### Your Hermes agent, on the couch.

You already use [Hermes Agent](https://github.com/NousResearch/hermes-agent) at
your desk. Serambi puts that same conversation on the tablet by your bed, the
phone in the kitchen, the old laptop on the sofa — a real app with its own icon,
not a browser tab you have to go hunting for.

The Mac still does the work. Nothing is published to the open internet.

**Small by design.** No build step, no account, no telemetry — one Python file
and a page. Serambi is the simple, no-frills alternative to bigger clients like
Hermes' own `hermes webapp` or [Kyllene](https://github.com/Giton22/kyllene):
a few things done plainly, and only those.

**Three times this beats walking back to the desk:**

- **11 p.m., already in bed.** *"Did the backup finish?"* Read the answer without
  getting up to check a terminal.
- **Hands wet in the kitchen.** A turn is blocked waiting for you to approve a
  shell command — tap **Allow** on the phone instead of abandoning it.
- **On the sofa, mid-conversation.** Reply to *that* message rather than scrolling
  back to work out what "it" referred to.

By default it listens on loopback only. To reach it from a tablet elsewhere, stay
on your LAN or join both devices to a private Tailscale mesh — a third party in
the *path*, even though it cannot read the traffic. That distinction is spelled
out in [Remote access](#remote-access-what-the-tunnel-sees).

```bash
git clone https://github.com/zulmusa/serambi && cd serambi
./scripts/install.sh          # finds Hermes, writes config, starts the panel
./bin/serambi --lan --pair    # prints an address and a one-time code
```

Then install the Android shell on the tablet (or just open the address in any
browser), type the code once, and it opens straight into your agent from then on.

Runs on **macOS, Linux and native Windows** — same panel, different supervisor.
See [docs/platforms.md](docs/platforms.md).

## Download

| For | Get | What it is |
| --- | --- | --- |
| **Android tablet or phone** | [Serambi-0.1.5-android.apk](https://github.com/zulmusa/serambi/releases/latest) | the full app — own icon, no browser chrome |
| **Mac** | [Serambi-0.1.5-macOS.dmg](https://github.com/zulmusa/serambi/releases/latest) | a desktop app — Dock icon, own window, Settings |
| **The panel itself** | *no download* | two files in this repo: clone it and run `./scripts/install.sh` |

Both downloads are **clients**. They need a panel running on a machine you
control, and that panel needs Hermes Agent. The Mac app needs one extra step on
first launch ([why](https://github.com/zulmusa/serambi/releases/latest)).

Building from source skips all of it: `./scripts/install.sh` for the panel,
`cd native && ./build.sh` for the Mac app, `cd android && ./build.sh` for the APK.

## What it looks like

![A turn streaming in on a phone](docs/img/demo.gif)

*One turn, on a phone: type, send, watch the answer arrive. No app switching, no
terminal, no browser tabs.*

![The Serambi panel in a desktop browser](docs/img/panel-desktop.png)

The panel renders the transcript straight from Hermes' own store: markdown,
tables, images and video, a live turn streaming in, approval cards you can answer,
and a reply arrow on every bubble. The agent picker, the model chip and the
thinking-level control are in the same screen — because switching which agent or
model you are talking to should not mean finding a different app.

A turn running **anywhere** — started from the desktop app, the CLI or a cron job —
shows up as a live badge in the top bar with what it is doing and how long it has
been going (an amber *no heartbeat* when the turn's lease stops renewing, so a
hung turn never looks like progress), and opens for live streaming when you click
it. Each session row in the sidebar carries how long ago it was last active
(`now`, `13h`, `1d`), right-aligned beside the message count.

**Alerts are opt-in.** The 🔔 button at the foot of the sidebar asks the browser
for notification permission; after that you get a notification when a reply is
ready or an approval is waiting while the tab is in the background (or the page is
open in the Android/macOS shells — those have no browser Notification API, so the
panel posts a real system notification through them).

---

### What it is

- a **sidecar**, not an agent — Hermes does the thinking, Serambi shows it
- **tablet-first**: a ~50 KB Android app with its own icon, built without Gradle
- **self-hosted by default**: loopback until you say otherwise, one shared token,
  and remote access over a private tailnet rather than an open port
- **honest about state**: it reads Hermes' own `state.db`, so you see the same
  sessions the desktop shows, including ones started elsewhere

### What it is not

- not a chatbot, and not a model — you need Hermes Agent installed and working
- not a hosted service; there is no server of mine in the path, ever
- not multi-user: one operator, one machine, one token. Treat the URL as a credential
- **not macOS-only.** The panel is one Python file on the standard library and
  runs wherever Hermes runs: **macOS, Linux and native Windows**. Only the
  installer and the supervision differ — launchd on macOS, a systemd user unit on
  Linux, a login Scheduled Task on Windows. Per-platform steps, including what is
  tested and what is not: **[docs/platforms.md](docs/platforms.md)**.

### Small by design

Serambi is meant to be small and light. It is for someone who wants a simple,
no-frills way to read and answer Hermes from a phone, tablet or second screen —
not a full workspace.

Deliberately **not** here:

- no config editor, no cron manager, no skills manager, no insights
- no subagents, checkpoints, bots or rooms
- no voice, no dictation, no watch apps, no push notifications through a broker
- no build toolchain, no account, no sign-in link, no telemetry

What that buys: a panel you can read in an afternoon, run on a Raspberry Pi or an
old laptop, and trust because there is not much of it.

If you want any of the above, use Hermes' own `hermes webapp` (the Desktop
workspace served by the gateway) or
[Kyllene](https://github.com/Giton22/kyllene) (Android, Wear OS, Pebble, desktop;
bots, rooms, subagents, checkpoints, scheduled jobs, config, insights). Both do
far more. Serambi is the one that does less, on purpose.

### Who it is for

Anyone already running Hermes Agent who wants it out of the terminal and off the
desk — on a tablet beside the bed, a phone in the kitchen, a laptop on the road.
And anyone who wants the simple, no-frills alternative to a bigger client.

---

### How is this different from Hermes' own Web UI?

Upstream has two things in this space.

**`hermes dashboard`** is the older, machine-level management surface: config, API
keys, skills, MCP, cron, profiles, sessions, and a Chat tab that embeds the real
TUI in xterm.js. It is marked *Deprecated* in the docs and the CLI says so too.

**`hermes webapp`** is the current one: the gateway serves the Hermes Desktop
workspace in a browser. It needs `webapp.enabled: true` and a one-use sign-in link
from `hermes webapp`, and that link is single-use and short-lived.

I opened the Webapp at 430x900 to check, and it is genuinely responsive: it renders
the Desktop workspace on a phone, with the Chats/Agents/Connections/Routines
sidebar, an agent switcher, a model picker and an effort control. If you want the
full workspace on a phone, **use the Webapp** — it does far more than this.

Serambi is the narrower thing, and deliberately so:

- **native shells** — an Android APK and a macOS app with their own icons and no
  browser chrome, so the phone doesn't need to run a sign-in flow or a browser tab
- **the transcript** — straight from `state.db`, laid out for a phone, including
  tables, with reply to a specific message
- **approvals from your pocket** — answer the card blocking a shell command from
  the device in your hand
- **one Python file** — no build step, no sign-in link; a paired token, loopback
  by default, LAN or Tailscale when you ask

If you're going to administer the agent from a browser, `hermes webapp` is the
better tool. This is for reading and answering it from the sofa.

### Other projects in the same space

- **Hermes' own `hermes webapp`** — the Desktop workspace served by the gateway;
  the full manager. Use it for config, cron, profiles, sessions.
- **[Kyllene](https://github.com/Giton22/kyllene)** — a far more complete native
  client for the same gateway: Android, Wear OS, Pebble, plus a desktop app for
  macOS/Windows/Linux, with bots and rooms, subagents, checkpoints, scheduled
  jobs, capability switches, config editing, insights, E2E push and an offline
  copy of recent chats. If you want the full client, **that is the one**.
- **Serambi** (this) — **small by design**: one Python file, a page any browser
  can open, plus thin WebView shells for Android and macOS. No build toolchain, no
  accounts, no sign-in link. It does fewer things than either of the above, and
  that is the point.

I would rather point you at the better tool than have you find it later and
wonder why I didn't mention it.

## Remote access: what the tunnel sees

Optional, and worth understanding before you turn it on. Serambi works entirely
on your LAN without it; the tunnel only exists to reach the panel from another
network.

When you run Tailscale, your traffic is protected by WireGuard, and the private
keys never leave your devices. That is a real guarantee, and it is also not the
whole picture.

| | |
| --- | --- |
| **Tailscale can see** | which devices are in your tailnet, their names, public keys and IPs; when each one connects; how many bytes move between them; the access rules you set |
| **Tailscale cannot see** | the contents of any packet — prompts, replies, files, your token |
| **When it is in the path** | always for coordination (login, key exchange, NAT discovery); for data only when a direct peer-to-peer path fails and traffic is relayed through a DERP server |
| **When it is not** | once a direct connection is established, packets go device-to-device |
| **What it could try** | insert a node into your tailnet — which is exactly what [Tailnet Lock](https://tailscale.com/kb/1230/tailnet-lock) exists to stop |

So: **Tailscale sees metadata, not content.** If metadata about which of your
devices talk to each other is unacceptable, don't use it — options below.

### Enable these if you do

- **2FA on the identity you signed in with** (Google, GitHub, Microsoft…). That
  account *is* your tailnet; the panel's token is the second lock, not the first.
- **Tailnet Lock** — new nodes must be signed by a node you already trust, so a
  compromised control plane cannot silently add one.
- **Device approval** in the admin console, and keep the tailnet to devices you
  physically control.
- **Keep the token secret.** One shared token, no per-user accounts, no second
  factor, no rate limiting on the panel itself.

### The risk that actually matters

The panel can submit prompts and answer the approval card that gates shell
commands. Anyone who reaches it can therefore run code on the machine that runs
your agent. That is the point of the tool and the reason to be careful:

- don't add devices to the tailnet you wouldn't hand a terminal
- a leaked token means re-pairing everything: delete `.access-token`, restart
- if the machine is compromised, the panel is not your containment boundary —
  it is a door into it

### If you would rather trust nobody

| Approach | Third party | Notes |
| --- | --- | --- |
| LAN only (`serambi --local`, or `--lan` on the same Wi-Fi) | none | default; no tunnel at all |
| SSH port-forward | none | `ssh -L 8791:127.0.0.1:8791 yourhost`, then open `http://127.0.0.1:8791` |
| Self-hosted WireGuard | none | you run the endpoint; more setup than Tailscale |
| [Headscale](https://github.com/juanfont/headscale) | yourself | open-source control plane; the mesh becomes yours to operate |

More setup detail and the traps: [docs/wan-access.md](docs/wan-access.md).

---

## Keywords

Search terms this is meant to answer — if you found it by one of these, it is the
right tool: **Hermes Agent sidecar**, **use Hermes Agent from a tablet**, **AI
agent web UI self-hosted**, **chat with my local agent from my phone**, **remote
access to an AI agent without a cloud**, **Tailscale web app**, **LAN-only agent
client**, **approval-gated shell access UI**, **Android client for a local LLM
agent**, **second screen for my coding agent**, **agent on my nightstand**,
**local-first agent interface**, **Hermes gateway client**.

Not for you if: you want a hosted product, you have no always-on machine to run
the agent on, or you would rather not run anything yourself.

---

## What you actually need

Serambi **drives Hermes**. It is not standalone software, and it will not
work without these:

| Requirement | Why | How to check |
| --- | --- | --- |
| **Hermes Agent installed** | the panel speaks Hermes' gateway WebSocket | `hermes --version` |
| **A python that can `import hermes_cli.gateway_client`** | the server runs on Hermes' own environment venv | `serambi --doctor` |
| **`state.db` with your sessions** | the transcript comes from it | `serambi --doctor` |
| **macOS / Linux / Windows** | the panel is OS-agnostic Python; the installer picks launchd, a systemd user unit, or a login Scheduled Task | [docs/platforms.md](docs/platforms.md) |

Optional: **Tailscale** for remote access, **Android SDK + JDK 17** for the
tablet app.

The installer looks for Hermes rather than assuming where it lives. If it cannot
find it, it tells you exactly what to pass instead of failing obscurely.

---

## Install

**There is nothing to download for the panel itself.** The web UI is
`app_gw.html` and the server is `server_gw.py`, both in this repository — clone
and run. The Releases page carries only the Android shell, because that is the
one piece that has to be compiled.

```bash
git clone https://github.com/zulmusa/serambi.git
cd serambi
./scripts/install.sh
```

It finds Hermes, asks for a port and a data directory, writes `config.env`,
renders the launch agents, and loads them. Then:

```bash
./bin/serambi             # open the panel
./bin/serambi --doctor    # re-check every prerequisite
./scripts/smoke-test.sh   # verify serving + the auth gate
```

Add it to your PATH if you want to run `serambi` from anywhere:

```bash
echo 'export PATH="$HOME/serambi/bin:$PATH"' >> ~/.zshrc
```

---

## What you have to configure

**Two things.** Everything else is discovered.

| Setting | Default | When you'd change it |
| --- | --- | --- |
| `SERAMBI_PORT` | `8791` | that port is taken |
| `SERAMBI_HOME` | `~/.serambi` | you keep state elsewhere |

`SERAMBI_VENV_PY` is set automatically to the Hermes environment it found. You only
touch it if Hermes lives in an unusual place. Every other key is documented in
`config.example.env`; all of them have working defaults.

Regenerate the launch agents any time:

```bash
./scripts/install.sh --yes --port 8791
```

---

## Reaching it from a tablet

**On the same Wi-Fi** — no tunnel needed:

```bash
serambi --lan        # binds 0.0.0.0, prints the URL
serambi --pair       # one-time code, single use, 30 minutes
```

Type the code on the tablet's lock screen. The device stores a token and stays
paired.

**From anywhere** — private network, no public URL, no open port:

```bash
brew install tailscale
./scripts/install.sh --tunnel
```

Then follow the printed login URL once, and publish:

```bash
tailscale serve --bg --http=80 http://127.0.0.1:8791
```

Your panel is then at `http://<machine>.<your-tailnet>.ts.net` — reachable only
by devices you have added, and encrypted end to end.

Read `docs/wan-access.md` before you expose it. Four things there will otherwise
cost you an evening: a proxy is not localhost, publishing means disabling the
idle exit, never retire a working tunnel before the replacement authenticates,
and some VPNs block the UDP that Tailscale prefers.

If something does not work, `docs/troubleshooting.md` is ordered by symptom and
says how to prove which layer is at fault before changing anything.

---

## Android app

A ~50 KB WebView shell, built with the SDK tools directly — no Gradle, no
network. Download `Serambi-0.1.5-android.apk` from
[Releases](https://github.com/zulmusa/serambi/releases/latest) if you just want
the app.

```bash
cd android
./build.sh                 # -> out/Serambi.apk
adb install -r out/Serambi.apk
```

Discovery, not assumption: the script finds the SDK, the newest build-tools and
platform, a JDK 17+, and a python with Pillow. It generates a per-install signing
key under `SERAMBI_HOME` — **never commit a keystore**; anyone holding it can ship
an "update" to your users.

The app asks for the panel's address once, then opens straight into it. UI
changes need no rebuild: the shell is a WebView onto the served page, and the
panel tells you when a new build is available.

---

## macOS app

A real `.app` for the desk: own Dock icon, own window and menu bar, no browser
chrome. 1.0 MB, built from `native/` with the Xcode command line tools — no
Xcode project, no signing identity required.

Download `Serambi-0.1.5-macOS.dmg` from [Releases](https://github.com/zulmusa/serambi/releases/latest)
and drag the app to Applications. It is ad-hoc signed rather than notarised, so
macOS blocks the first launch — allow it once in **System Settings ▸ Privacy &
Security ▸ Open Anyway**, or clear the flag with
`xattr -d com.apple.quarantine /Applications/Serambi.app`.

Or build it, which avoids Gatekeeper entirely:

```bash
cd native
./build.sh                 # compiles, ad-hoc signs, installs to /Applications
./build.sh --no-install    # leaves ./build/Serambi.app instead
```

On first launch it opens the panel; if the panel is not running it starts it.
Nothing about the machine is compiled in.

**Serambi ▸ Settings… (⌘,)** holds the server address, a checkbox for starting the
panel automatically, and a **Test** button that checks the address before you
save. The address can be a loopback port for a panel on this Mac, or a tailnet
name for one elsewhere.

**Serambi ▸ About Serambi** carries the version, the MIT licence, the copyright
and the Hermes attribution — the terms this is built on, where a user will
actually look for them.

Two details worth knowing:

- The build declares `NSAllowsArbitraryLoads`, because the panel is served over
  plain HTTP on loopback or a tailnet. Without it, WKWebView silently refuses to
  load, and the app looks broken with no error.
- It only starts a server for a **loopback** address. Point it at a tailnet name
  and it treats the panel as somebody else's process, exactly as it should.

---

## Security, plainly

This panel can read every session, submit prompts, and answer the approval card
that gates shell commands. Treat the URL as a credential.

- Loopback clients are trusted. Anything arriving over the network needs a token
  (`.access-token`, mode `0600`).
- **A reverse proxy is not localhost.** Requests carrying `X-Forwarded-For` are
  treated as remote even though they arrive from `127.0.0.1` — otherwise every
  device on your VPN would bypass auth.
- Prefer a private network over a public URL. There is no second factor, no user
  accounts, and no rate limiting: this is a single-operator tool.
- If a token leaks, rotate it by deleting `$SERAMBI_HOME/.access-token` and
  restarting; every device must then pair again.

---

## Layout

```
bin/serambi          launcher: start, stop, pair, doctor
server_gw.py            HTTP + SSE server on Hermes' gateway socket
app_gw.html             the whole UI, one file, no build step
scripts/install.sh      discovery, config, launch agents
scripts/uninstall.sh    remove it, keep or purge data
scripts/smoke-test.sh   serving + auth-gate checks
scripts/healthcheck.py  restarts a wedged tunnel
templates/              launch agents, rendered with your paths
android/                the tablet shell
native/                 the macOS app (Swift, no Xcode project)
docs/                   remote access, architecture
```

`config.env` and everything in `$SERAMBI_HOME` are yours and are gitignored.

---

## Support this

Serambi is free, MIT, and has no business model. If it saved you from squinting
at a terminal, you're welcome to buy me a coffee — entirely optional, and nothing
in the tool is gated behind it.

- **Star the repo** — that's how the next person searching for this finds it
- **Report a bug or a rough edge** — an issue with the version and the exact
  command is worth more than a donation
- **Tell one person** who keeps walking back to their desk to check on an agent

No donations yet — there is no link to click, so nothing here pretends otherwise.
If it ever appears it will be optional, and nothing in the tool will be gated
behind it.

## Contributing

Issues and pull requests are welcome. Before you commit, run:

```bash
python3 scripts/privacy_check.py     # no paths, names, keys or tokens
./scripts/smoke-test.sh              # serving + auth gate
```

The privacy gate runs automatically on commit once `scripts/install.sh` has
pointed `core.hooksPath` at `.githooks`. See `docs/publishing.md` for why it is
strict: this repo is a tool, and it must never carry the identity of the machine
that built it.

## Licence and copyright

MIT — see [LICENSE](LICENSE).

Copyright © 2026 **zul.musa** <zulmusa@users.noreply.github.com>.

Serambi is an independent sidecar, not affiliated with or endorsed by Nous
Research. It depends on **Hermes Agent**, MIT, Copyright © 2025 Nous Research,
which is a separate download and is not bundled here.
