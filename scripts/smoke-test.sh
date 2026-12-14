#!/usr/bin/env bash
# End-to-end check: does the panel answer, and does the auth gate actually gate?
# Exits non-zero on the first failure so it can run in CI after an install.
#
# Uses python3 for the requests rather than curl: curl is absent on a fresh
# Debian, and the panel itself cannot run without python3, so python3 is the one
# dependency always present. (Found on a real Debian 13 install.)
set -u
SELF=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CONFIG="${SERAMBI_CONFIG:-}"
_LIVE="${SERAMBI_HOME:-$HOME/.serambi}/config.env"
[ -z "$CONFIG" ] && [ -f "$_LIVE" ] && CONFIG="$_LIVE"
[ -z "$CONFIG" ] && [ -f "$SELF/config.env" ] && CONFIG="$SELF/config.env"
# shellcheck disable=SC1090
[ -n "$CONFIG" ] && [ -f "$CONFIG" ] && . "$CONFIG"
PORT="${SERAMBI_PORT:-8791}"
BASE="http://127.0.0.1:$PORT"
DATA="${SERAMBI_HOME:-$HOME/.serambi}"

exec python3 - "$BASE" "$DATA" <<'PY'
import os, sys, urllib.error, urllib.request

base, data = sys.argv[1], sys.argv[2]
failed = 0

def ok(msg):    print("  ok    %s" % msg)
def bad(msg):
    global failed
    failed = 1
    print("  FAIL  %s" % msg)

def get(path, headers=None, timeout=5):
    req = urllib.request.Request(base + path, headers=headers or {})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")
    except Exception as e:
        return 0, str(e)

print("Serambi smoke test - %s" % base)

code, body = get("/api/health")
ok("health answers 200") if code == 200 else bad("health returned %s" % code)
ok("health reports readiness") if '"ready"' in body else bad("health payload unexpected")

code, body = get("/")
ok("UI is served") if code == 200 else bad("UI returned %s" % code)
ok("page is the panel") if "Serambi" in body else bad("page title missing")

# The gate: forwarded requests must NOT be trusted as local.
code, _ = get("/api/sessions", {"X-Forwarded-For": "203.0.113.9"})
ok("forwarded request without token is refused") if code == 401 \
    else bad("forwarded request returned %s (expected 401)" % code)

token = ""
try:
    token = open(os.path.join(data, ".access-token")).read().strip()
except OSError:
    pass
if token:
    code, _ = get("/api/sessions", {"X-Forwarded-For": "203.0.113.9",
                                    "Cookie": "awang_token=" + token})
    ok("forwarded request with token is allowed") if code == 200 \
        else bad("token request returned %s (expected 200)" % code)
else:
    bad("no access token at %s/.access-token" % data)

print()
print("all checks passed" if not failed else "FAILURES - see above")
sys.exit(failed)
PY
