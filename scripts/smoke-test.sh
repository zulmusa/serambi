#!/usr/bin/env bash
# End-to-end check: does the panel answer, and does the auth gate actually gate?
# Exits non-zero on the first failure so it can run in CI after an install.
set -u
SELF=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CONFIG="${SERAMBI_CONFIG:-$SELF/config.env}"
# shellcheck disable=SC1090
[ -f "$CONFIG" ] && . "$CONFIG"
PORT="${SERAMBI_PORT:-8791}"
BASE="http://127.0.0.1:$PORT"
fail=0
ok()   { printf '  ok    %s\n' "$1"; }
bad()  { printf '  FAIL  %s\n' "$1"; fail=1; }

echo "Serambi smoke test — $BASE"

code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$BASE/api/health")
[ "$code" = "200" ] && ok "health answers 200" || bad "health returned $code"

curl -s --max-time 5 "$BASE/api/health" | grep -q '"ready"' \
  && ok "health reports readiness" || bad "health payload unexpected"

code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$BASE/")
[ "$code" = "200" ] && ok "UI is served" || bad "UI returned $code"

body=$(curl -s --max-time 5 "$BASE/")
printf '%s' "$body" | grep -q 'Serambi' && ok "page is the panel" || bad "page title missing"

# The gate: forwarded requests must NOT be trusted as local.
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
  -H 'X-Forwarded-For: 203.0.113.9' "$BASE/api/sessions")
[ "$code" = "401" ] && ok "forwarded request without token is refused" \
  || bad "forwarded request returned $code (expected 401)"

code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
  -H "Cookie: awang_token=$(cat "${SERAMBI_HOME:-$HOME/.serambi}/.access-token" 2>/dev/null)" \
  -H 'X-Forwarded-For: 203.0.113.9' "$BASE/api/sessions")
[ "$code" = "200" ] && ok "forwarded request with token is allowed" \
  || bad "token request returned $code (expected 200)"

echo
[ "$fail" = "0" ] && echo "all checks passed" || echo "FAILURES — see above"
exit "$fail"
