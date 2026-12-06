# Publishing this

The repo is a tool. It must never carry the identity of the machine that made
it. This is the checklist to keep that true.

## What must never be committed

| Never | Why |
| --- | --- |
| `config.env` | your paths, your port, your data dir |
| `.access-token` | it is the only thing standing between a network client and a shell |
| `*.keystore`, `*.jks` | anyone holding it can ship an "update" to your users |
| `state.db`, `plugin-data/` | your conversations |
| `*.log`, `*.state` | runtime traces with paths in them |
| `android/build/`, `android/out/` | build artefacts, and stale ones lie |
| absolute home paths | they name a person |
| tailnet / machine names | they name a network |

## The gate

`scripts/privacy_check.py` scans for those, plus phone numbers, email
addresses, API-key shapes and private keys. It runs automatically before every
commit:

```bash
git config core.hooksPath .githooks     # already set by the install
```

Manual run:

```bash
python3 scripts/privacy_check.py            # what is tracked
python3 scripts/privacy_check.py --staged   # what is about to be committed
python3 scripts/privacy_check.py --all      # everything on disk
```

If it blocks you, fix the file. Do not add an exception unless the match is
genuinely not personal — the file has one example already (a CIDR range in
prose is not a host).

## Committing as a handle, not a person

```bash
git config user.name  "zul.musa"
git config user.email "zul.musa@users.noreply.github.com"
```

Git commits embed the author address permanently and publicly. The noreply form
exposes a handle and nothing else. Never commit with a real address "just this
once" — rewriting history afterwards is painful and usually incomplete.

## Publish private first

```bash
gh repo create serambi --private --source . --remote origin --push
```

Run it private for a day. Read your own repo as a stranger would: does the
README explain the Hermes dependency in the first screen? Does a fresh clone
install? Then flip it public.

## Before flipping public

1. `git log --format='%an <%ae>' | sort -u` — only the handle should appear.
2. `python3 scripts/privacy_check.py --all` on a clean clone, not just here.
3. Fresh-clone install on a different account or a VM: `./scripts/install.sh`,
   `./bin/serambi --doctor`, `./scripts/smoke-test.sh`.
4. Search the repo for your own name, hostname and tailnet name — the scanner
   covers these, but do it by eye once too.
5. Check no issue/PR text, commit message or branch name mentions a real path.

## If you publish a leaked secret

Rotate first, apologise second. Deleting the file is not enough: it lives in
history, in forks, and in caches.

- panel token → delete `$SERAMBI_HOME/.access-token`, restart, re-pair devices
- Android key → new keystore, new package suffix, tell users to reinstall
- any real API key → revoke at the provider immediately

## After publishing

Keep your own deployment on the same code, with your values in `config.env`.
If your private setup drifts from the public repo, you will fix one and rot the
other.
