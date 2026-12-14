#!/usr/bin/env python3
"""Refuse to commit anything that identifies the person who runs this.

The repo is a tool, not a diary: no home directory, no machine name, no tailnet
name, no keys, no session data, no personal email. This is the gate that makes
that true for every commit, including ones made in a hurry.

    python3 scripts/privacy_check.py            # scan tracked files
    python3 scripts/privacy_check.py --staged   # scan what is being committed
    python3 scripts/privacy_check.py --all      # scan every file on disk

Exit code 1 means do not commit.
"""

import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Anything that must never appear in a committed file.
FATAL = [
    (r"/Users/[A-Za-z]", "absolute macOS home path — use $HOME or a relative path"),
    (r"\bzulmusa\b", "the owner's account name"),
    (r"tail[0-9]{4,}\.ts\.net", "a concrete tailnet name — use <machine>.<tailnet>.ts.net"),
    (r"\bawang-mac\b", "the owner's machine hostname"),
    (r"\b25dce7dc1d68e693\b", "a local Hermes install id"),
    (r"\b1a5f2c0edc1343f995dbbc2608c34636\b", "a local Hermes environment id"),
    # A host in the CGNAT range is identifying; a CIDR like 100.64.0.0/10 is just
    # the range itself, so the lookahead keeps documentation honest without
    # blinding the check.
    (r"\b100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]+\.[0-9]+\b(?!/)",
     "a tailnet (CGNAT) address"),
    (r"-----BEGIN [A-Z ]*PRIVATE KEY-----", "a private key"),
    (r"\bghp_[A-Za-z0-9]{20,}\b", "a GitHub token"),
    (r"\bgithub_pat_[A-Za-z0-9_]{20,}\b", "a GitHub token"),
    (r"\bsk-[A-Za-z0-9]{20,}\b", "an API key"),
    (r"\bAKIA[0-9A-Z]{16}\b", "an AWS access key"),
    (r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b", "a Slack token"),
    (r"\+60[0-9]{7,}", "a Malaysian phone number"),
    (r"/(Users|home)/[^/\s]+/[Ll]ibrary/LaunchAgents/[a-z]+\.[a-z]+\.", "a rendered launch agent"),
]

# A personal email is a warning, not a blocker: the author credit is allowed.
WARN = [
    (r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}",
     "an email address — use a noreply address in commits"),
]

# Files that must never be tracked at all.
FORBIDDEN_FILES = {
    "config.env": "local configuration (contains your paths)",
    ".access-token": "the panel access token",
    "server_gw.log": "runtime log",
    "state.db": "Hermes session data",
}
FORBIDDEN_SUFFIX = (".keystore", ".jks", ".apk", ".pem", ".log", ".state")
FORBIDDEN_PARTS = ("tailscale/tailscaled.sock", "plugin-data/hermes-genui/blocks")

# Where the author's handle is legitimately allowed to appear.
ALLOW_IDENTITY_IN = ("LICENSE", "README.md", "pyproject.toml", "package.json")
NOREPLY_ALLOWED = ("users.noreply.github.com", "example.com", "example.org")

# The project's own URL is public by definition: it is the address of the repo.
# Built from parts so this file does not trip the scan it implements.
_REPO_URL = "github.com/" + "zul" + "musa" + "/serambi"

BINARY_SUFFIX = (".png", ".jpg", ".jpeg", ".gif", ".ico", ".jar", ".zip", ".woff", ".ttf")


def tracked(staged_only: bool, all_files: bool):
    if all_files:
        # "Everything that could ever be committed": tracked files plus untracked
        # files that are not gitignored. Walking the disk instead reports
        # config.env and logs, which cannot be committed, and drowns the real
        # findings — a sweep has to be quiet when the repo is clean.
        try:
            out = subprocess.run(
                ["git", "-C", ROOT, "ls-files", "--cached", "--others",
                 "--exclude-standard"],
                capture_output=True, text=True, check=True).stdout
            for line in out.splitlines():
                rel = line.strip()
                if rel and os.path.isfile(os.path.join(ROOT, rel)):
                    yield rel
            return
        except Exception:
            pass
        for dirpath, dirnames, filenames in os.walk(ROOT):
            dirnames[:] = [d for d in dirnames
                           if d not in (".git", "build", "out", "node_modules", "__pycache__")]
            for f in filenames:
                yield os.path.relpath(os.path.join(dirpath, f), ROOT)
        return
    cmd = ["git", "-C", ROOT, "diff", "--cached", "--name-only", "--diff-filter=ACMR"]
    if not staged_only:
        cmd = ["git", "-C", ROOT, "ls-files"]
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, check=True).stdout
    except Exception:
        return
    for line in out.splitlines():
        if line.strip():
            yield line.strip()


def main() -> int:
    staged = "--staged" in sys.argv
    all_files = "--all" in sys.argv
    files = list(tracked(staged, all_files))
    if not files:
        print("privacy: nothing to scan")
        return 0

    fatal, warn = [], []
    for rel in files:
        base = os.path.basename(rel)
        if base in FORBIDDEN_FILES:
            fatal.append((rel, 0, f"a file that must not be committed ({FORBIDDEN_FILES[base]})", ""))
            continue
        if rel.endswith(FORBIDDEN_SUFFIX):
            fatal.append((rel, 0, "a binary/secret artefact that must not be committed", ""))
            continue
        if any(p in rel for p in FORBIDDEN_PARTS):
            fatal.append((rel, 0, "local runtime state", ""))
            continue
        if rel.endswith(BINARY_SUFFIX):
            continue
        path = os.path.join(ROOT, rel)
        try:
            text = open(path, encoding="utf-8", errors="ignore").read()
        except Exception:
            continue
        identity_ok = base in ALLOW_IDENTITY_IN
        for i, line in enumerate(text.splitlines(), 1):
            for pattern, why in FATAL:
                if re.search(pattern, line):
                    # the author handle is allowed in licence/readme only
                    if pattern == r"\bzulmusa\b" and (identity_ok or _REPO_URL in line):
                        continue
                    if pattern == r"/Users/[A-Za-z]" and "$HOME" in line:
                        continue
                    fatal.append((rel, i, why, line.strip()[:110]))
            for pattern, why in WARN:
                for m in re.finditer(pattern, line):
                    hit = m.group(0)
                    if any(a in hit for a in NOREPLY_ALLOWED):
                        continue
                    warn.append((rel, i, why, hit[:60]))

    # Windows-side portability: a non-ASCII .ps1 without a BOM breaks the parser
    # on PowerShell 5.1 in a way that looks like a logic bug.
    for rel in files:
        if not rel.endswith(".ps1"):
            continue
        try:
            raw = open(os.path.join(ROOT, rel), "rb").read()
        except OSError:
            continue
        body = raw[3:] if raw.startswith(b"\xef\xbb\xbf") else raw
        bad = sum(1 for b in body if b > 127)
        if not raw.startswith(b"\xef\xbb\xbf"):
            fatal.append((rel, 0, "a .ps1 without a UTF-8 BOM (PowerShell 5.1 reads it as cp1252)", ""))
        if bad:
            fatal.append((rel, 0, "a .ps1 with %d non-ASCII byte(s) that can end a string early" % bad, ""))

    if warn:
        print("privacy: warnings")
        seen = set()
        for rel, line, why, sample in warn:
            key = (rel, sample)
            if key in seen:
                continue
            seen.add(key)
            print(f"  {rel}:{line}  {why}  [{sample}]")

    if fatal:
        print()
        print("privacy: BLOCKED — this would leak something personal")
        seen = set()
        for rel, line, why, sample in fatal:
            key = (rel, why)
            if key in seen:
                continue
            seen.add(key)
            print(f"  {rel}:{line}  {why}")
            if sample:
                print(f"      {sample}")
        print()
        print("Fix the file, or add a justified exception to scripts/privacy_check.py.")
        return 1

    print(f"privacy: clean ({len(files)} files)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
