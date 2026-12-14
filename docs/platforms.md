# Running Serambi on macOS, Linux and Windows

The **panel** is one Python file on the standard library plus Hermes' own client.
It runs wherever Hermes runs. What differs per platform is how it is *installed*
and *kept running* — that is what this page covers.

| Platform | Panel | Installer | Supervised by | Remote access |
| --- | --- | --- | --- | --- |
| **macOS** | yes | `scripts/install.sh` | launchd agent | `tailscale serve` (bundled userspace tunnel) |
| **Linux** | yes | `scripts/install.sh` | **systemd user unit** | system `tailscale serve` |
| **Windows** (native) | yes | `scripts/install.ps1` | Scheduled Task at logon | Tailscale for Windows |

Honest status, per platform:

- **macOS** — developed and tested here; the daily driver.
- **Linux** — **tested** on Debian 13 (trixie), arm64, under VMware Fusion:
  `install.sh` wrote and enabled the systemd user unit, `systemctl --user
  is-active` reported `active`, `kill -9` on the main PID was recovered by
  `Restart=always`, and `/api/health`, the UI, `/api/sessions`, `/api/agents`,
  `/api/pair`, `/api/open` and `smoke-test.sh` (6/6) all passed. `uninstall.sh`
  removed the unit and left nothing listening. Two real bugs came out of that
  run: the systemd unit hardcoded four env vars (so `config.env` edits never
  reached the service), and the launcher assumed `curl` — a fresh Debian has
  none, which made `--status` report "not running" on a healthy install.
- **Windows** — **the panel is tested** on Windows 11 Pro ARM (build 26300),
  Python 3.12.10: it spawned, served `/api/health` (200), the UI (contains the
  marker), `/api/pair` (minted a code) and `/api/agents`, and shut down cleanly;
  `schtasks` create + delete passed. **Not yet exercised on Windows:**
  `install.ps1` end to end and the gateway attach — both need Hermes installed in
  that machine, which the test box did not have.

That Windows run came from `scripts/windows-selftest.ps1` and found three real
bugs before it passed: the Microsoft Store `python` shim being mistaken for an
interpreter, a cp1252 parse break from a non-ASCII `.ps1`, and a selftest that
spawned an interpreter it had already rejected.

If you run it, an issue with the exact command and output is worth more than a
report saying "doesn't work" — every bug above was found from one pasted
transcript.

---

## macOS

```bash
git clone https://github.com/zulmusa/serambi && cd serambi
./scripts/install.sh
./bin/serambi --pair
```

`install.sh` writes three launch agents into `~/Library/LaunchAgents`:

- `com.serambi.panel` — the panel itself
- `com.serambi.awake` — `caffeinate`, so the Mac does not idle off the network
  (a sleeping Mac is an unreachable panel). Disable with `SERAMBI_KEEP_AWAKE=0`
- `com.serambi.tunnel` — only if you said yes to Tailscale

Desktop app: download the `.dmg` from
[Releases](https://github.com/zulmusa/serambi/releases/latest), drag it to
Applications, and allow it once in **System Settings ▸ Privacy & Security**
(it is ad-hoc signed, not notarised).

---

## Linux

Same script, different supervisor. It detects `uname -s` and writes a **systemd
user unit** instead of launchd agents.

```bash
git clone https://github.com/zulmusa/serambi && cd serambi
./scripts/install.sh
./bin/serambi --pair
```

What it does:

1. writes `~/.config/systemd/user/com.serambi.panel.service`
2. `systemctl --user daemon-reload`
3. `systemctl --user enable --now com.serambi.panel`

**The unit is a *user* unit, deliberately.** The panel must read the Hermes state
that belongs to your user; a system unit would either need root or the wrong
`HOME`.

### Make it survive logout

A user unit stops when your last session ends — which is exactly wrong on a
headless box:

```bash
loginctl enable-linger "$USER"
```

`install.sh` tells you if lingering is off. Without it the panel runs until you
close your SSH session, then dies quietly.

### What a bare Linux box needs

Only `bash`, `sed`, `awk` and `python3` — no `git`, no `curl`, no `pip`. The
panel talks to Hermes over its own gateway client and to the browser over
`http.server`; every HTTP probe in the launcher falls back to `python3` when
`curl` is absent (Debian 13 ships without it).

### If there is no systemd

Containers, Alpine, and WSL-without-systemd have no `systemctl`. The installer
detects that and prints the manual command instead of pretending:

```bash
SERAMBI_HOME=~/.serambi SERAMBI_PORT=8791 python3 /path/to/serambi/server_gw.py
```

### Remote access

Use the **system** Tailscale, not a private daemon:

```bash
tailscale serve --bg --http=80 http://127.0.0.1:8791
```

Then the panel is at `http://<machine>.<your-tailnet>.ts.net/`.

> Port 80 only, by hostname. `tailscale serve` routes by the `Host` header, so
> asking for the tailnet **IP** returns 404 even when everything is healthy. Use
> the DNS name.

### Firewall

If `ufw`/`firewalld` is on and the panel is bound to `0.0.0.0` (`--lan`), allow
the port, or keep it on loopback and reach it through Tailscale — which is the
recommended shape anyway:

```bash
sudo ufw allow 8791/tcp     # only if you actually want LAN exposure
```

---

## Windows (native)

Hermes supports native Windows — it installs under `%LOCALAPPDATA%\hermes` — so
the panel supports it too, from PowerShell.

```powershell
git clone https://github.com/zulmusa/serambi
cd serambi
.\scripts\install.ps1
```

What it does:

1. finds a Python that can `import websockets, hermes_cli.gateway_client`
   (tries `py -3`, `python`, then Hermes' own environment; override with
   `-PyExe C:\path\python.exe`)
2. writes `%USERPROFILE%\.serambi\config.env` and a token
3. writes `%USERPROFILE%\.serambi\start-panel.cmd` — Scheduled Tasks cannot carry
   environment variables, so the launcher owns them
4. registers the **Scheduled Task** `Serambi panel` at logon (per-user, no admin
   rights, nothing installed system-wide)

Then:

```powershell
.\bin\serambi.ps1 --status
.\bin\serambi.ps1 --pair
.\bin\serambi.ps1 --stop
```

**Windows has no Python by default, and `python` lies.** A fresh Windows ships an
"App execution alias" at `%LOCALAPPDATA%\Microsoft\WindowsApps\python.exe` which
is not an interpreter — run it and it says *"Python was not found; run without
arguments to install from the Microsoft Store"*. Serambi rejects that path by
name, so you get "no usable python" instead of a panel that dies at startup.

Install **Hermes first**: it brings its own python and Serambi uses it. If you
would rather supply one, `winget install Python.Python.3.12` and pass it with
`-PyExe`.

Notes and limits:

- Serambi looks for Hermes under `%LOCALAPPDATA%\hermes`. A non-standard install
  needs `HERMES_HOME` set to the directory **containing** `hermes-agent` and
  `state.db`.
- No desktop app for Windows. The panel is a web UI; use a browser, or install
  the PWA from Edge/Chrome ("Install this site as an app") if you want an icon.
- Firewall: the first run may prompt to allow Python on the private network. If
  you only use Tailscale, deny it — the tunnel reaches `127.0.0.1` directly.

### Verify it on a machine you have

A self-test that exercises the Windows path and prints a PASS/FAIL report — paste
it into a GitHub issue if anything fails:

```powershell
$zip="$env:TEMP\serambi.zip"; $dst="$env:TEMP\serambi"
iwr https://codeload.github.com/zulmusa/serambi/zip/refs/heads/main -OutFile $zip
Expand-Archive $zip -DestinationPath $dst -Force
powershell -ExecutionPolicy Bypass -File "$dst\serambi-main\scripts\windows-selftest.ps1" -TestTask
```

It runs a throwaway panel on port 8799 in a temp directory, checks `/api/health`,
the UI, `/api/pair` and `/api/agents`, and (with `-TestTask`) proves Scheduled
Task registration works for your user — then cleans up. It does not touch an
existing Serambi install, and the installer dry-run only happens when Hermes is
present.

### Remote access

Install Tailscale for Windows, then:

```powershell
tailscale serve --bg --http=80 http://127.0.0.1:8791
```

Same rule as Linux: hostname, port 80, not the tailnet IP.

---

## Uninstall

| Platform | Command |
| --- | --- |
| macOS, Linux | `./scripts/uninstall.sh` (add `--purge` to delete the data dir) |
| Windows | `schtasks /Delete /TN "Serambi panel" /F` then delete `%USERPROFILE%\.serambi` and the checkout |

`uninstall.sh` refuses to delete a unit or agent that does not look like one of
ours (it checks for `server_gw.py` before removing anything).

---

## Testing a change without touching the live install

Both installers support a rehearsal that writes nothing to the system:

```bash
# pretend to be Linux, write only under /tmp
SERAMBI_OS=Linux SERAMBI_DRY_RUN=1 SERAMBI_UNIT_DIR=/tmp/units \
  ./scripts/install.sh --port 8891 --data-dir /tmp/serambi-test \
  --label com.test.serambi --no-tunnel --venv ~/.serambi/venv/bin/python

# windows
.\scripts\install.ps1 -Port 8891 -DataDir "$env:TEMP\serambi-test" -DryRun -NoTask
```

This matters more than it sounds: an earlier version wrote `config.env` into the
checkout, so a rehearsal silently repointed the *live* launcher at the test port.
Config now lives with the data dir (`$SERAMBI_HOME/config.env`), and the repo copy
is only read as a legacy fallback.
