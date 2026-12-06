# Serambi

**A sidecar you put next to [Hermes Agent](https://github.com/NousResearch/hermes-agent) so you can use it from your tablet — or any browser — without a cloud in the middle.**

Hermes runs on your computer and does the work. Serambi is the pane of glass:
reply to a specific message, watch a turn stream live, answer the approval card
that gates a shell command, all from the sofa. It talks to your agent over your
own private network, so nothing is published to the internet.

```bash
git clone https://github.com/zulmusa/serambi && cd serambi
./scripts/install.sh          # finds Hermes, writes config, starts the panel
./bin/serambi --lan --pair    # prints an address and a one-time code
```

Then install the Android shell on the tablet (or just open the address in a
browser), type the code once, and it opens straight into your agent from then on.

### What it is

- a **sidecar**, not an agent — Hermes does the thinking, Serambi shows it
- **tablet-first**: a 45 KB Android app with its own icon, built without Gradle
- **self-hosted by default**: loopback until you say otherwise, one shared token,
  and remote access over a private tailnet rather than an open port
- **honest about state**: it reads Hermes' own `state.db`, so you see the same
  sessions the desktop shows, including ones started elsewhere

### What it is not

- not a chatbot, and not a model — you need Hermes Agent installed and working
- not a hosted service; there is no server of mine in the path, ever
- not multi-user: one operator, one machine, one token. Treat the URL as a credential
- not cross-platform yet: launch agents, `lsof` and the desktop app are macOS

### Who it is for

Anyone already running Hermes Agent who wants it out of the terminal and off the
desk — on a tablet beside the bed, a phone in the kitchen, a laptop on the road.

---

## Keywords

So the right people can find it — Hermes Agent sidecar, web UI for a local LLM
agent, tablet client for an AI agent, self-hosted agent chat panel, AI agent
remote access without a cloud, Tailscale-served web app, Hermes gateway client,
Android WebView agent client, local-first LLM interface, approval-gated shell
access UI.

---

## What you actually need

Serambi **drives Hermes**. It is not standalone software, and it will not
work without these:

| Requirement | Why | How to check |
| --- | --- | --- |
| **Hermes Agent installed** | the panel speaks Hermes' gateway WebSocket | `hermes --version` |
| **A python that can `import hermes_cli.gateway_client`** | the server runs on Hermes' own environment venv | `serambi --doctor` |
| **`state.db` with your sessions** | the transcript comes from it | `serambi --doctor` |
| macOS | launch agents, `lsof`, and the optional desktop app | — |

Optional: **Tailscale** for remote access, **Android SDK + JDK 17** for the
tablet app.

The installer looks for Hermes rather than assuming where it lives. If it cannot
find it, it tells you exactly what to pass instead of failing obscurely.

---

## Install

```bash
git clone <your-fork-url> serambi
cd serambi
./scripts/install.sh
```

It finds Hermes, asks for a port and a data directory, writes `config.env`,
renders the launch agents, and loads them. Then:

```bash
./bin/serambi            # open the panel
./bin/serambi --doctor    # re-check every prerequisite
./scripts/smoke-test.sh      # verify serving + the auth gate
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
serambi --pair       # one-time code, single use, 15 minutes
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

---

## Android app

A 45 KB WebView shell, built with the SDK tools directly — no Gradle, no
network.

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
- **Donations** are welcome too. The link isn't live yet; ask in an issue and it
  will be. Nothing here is ever gated behind it.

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
