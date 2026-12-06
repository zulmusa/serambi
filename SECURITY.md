# Security

Serambi is a remote control for an AI agent that can run commands on your
machine. Read this before exposing it to anything but `127.0.0.1`.

## What it can do

- read every Hermes session on the machine
- submit prompts (which is running an agent, not a chatbot reply)
- **answer the approval prompt that gates a shell command** — approving is
  equivalent to running the command yourself

Anyone who can reach the panel and present the token can do all three.

## Threat model

| Assumption | Reality |
| --- | --- |
| One operator | there are no user accounts, no per-user permissions, no audit log per person |
| One shared token | stored in `.access-token` (mode 0600); no rotation schedule, no expiry |
| The network is the outer wall | loopback is trusted; every other client needs the token |
| The tunnel is optional | without it the panel never leaves your machine |

Deliberate non-goals: multi-tenancy, second factor on the panel itself, rate
limiting, and fine-grained scopes. If you need those, this is the wrong tool.

## Recommended posture

1. **Loopback by default.** Only bind `0.0.0.0` when you actually need the LAN.
2. **Prefer a private mesh over a public URL.** A tunnel that only your devices
   can join is meaningfully different from a port on the internet.
3. **2FA on the identity that owns the mesh.** That account is the real lock —
   `docs/publishing.md` covers why the token is the second one.
4. **Enable Tailnet Lock** if you use Tailscale: new nodes must be signed by a
   node you already trust, so a compromised control plane cannot add one.
5. **Treat the URL as a credential.** No second factor, no rate limiting, so a
   leaked token is a shell.
6. **Don't run it as a user with more access than your agent needs.**

## What the tunnel sees

Metadata, not content — which devices exist, when they connect, how many bytes
move. Packet contents are WireGuard-encrypted with keys that never leave your
devices. The README's *Remote access: what the tunnel sees* section is the
detailed version, including how to avoid a third party entirely.

## Reporting a vulnerability

Please **do not open a public issue** for a security problem.

Use GitHub's private advisory form:
<https://github.com/zulmusa/serambi/security/advisories/new>

Include the version (or commit), what you did, and what happened. If it is a
leak of your own data rather than a flaw in the code, say so explicitly — the
advice differs.

Expect an acknowledgement rather than a bounty; this is a single-maintainer
project with no funding for one.
