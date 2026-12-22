#!/usr/bin/env python3
"""Serambi — gateway-backed chat surface with reply-to-bubble and TRUE overlay.

Why this exists: the first version spawned `hermes chat` per turn, so its turns
belonged to its own process and a turn running elsewhere was invisible. This one
drives the Hermes gateway WebSocket (the same backend the desktop uses), so:

  * the session list IS the real Hermes session list (desktop sessions included)
  * opening a session renders its real transcript from the owner's snapshot
  * subscribing to a session receives its LIVE frames even when the turn was
    started by another window — or by the desktop app itself
  * any number of viewers can watch one running turn at once

Transport: one persistent `connect_gateway()` client on a private asyncio loop,
with a fan-out of per-subscriber queues so HTTP/SSE handlers can each follow the
same frames. Reply-to-bubble is a UI construct: the quoted text is prefixed to
the submitted prompt.
"""
from __future__ import annotations

import asyncio
import gzip
import html
import json
import os
import queue
import re
import secrets
import sys
import threading
import time
import traceback
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

HOME = os.path.expanduser("~")

# The code lives where it was cloned; the data lives in a directory the user
# owns. Keeping them apart is what makes this installable on another machine:
# nothing here may name a specific user or checkout.
APP_DIR = os.path.dirname(os.path.abspath(__file__))
APP_PATH = os.path.join(APP_DIR, "app_gw.html")


def _data_dir() -> str:
    raw = os.environ.get("SERAMBI_HOME") or os.path.join(HOME, ".serambi")
    path = os.path.expanduser(raw)
    try:
        os.makedirs(path, exist_ok=True)
    except Exception:
        pass
    return path


DATA_DIR = _data_dir()

# Where the Hermes install keeps its state. Overridable for a non-standard
# install; the gateway client is imported from the venv that runs this file.
def _default_hermes_dir() -> str:
    """Where Hermes keeps its state on this OS.

    Hermes installs to ``~/.hermes`` on macOS and Linux, but to
    ``%LOCALAPPDATA%\\hermes`` on native Windows. Guessing the Unix path there
    finds no state.db and no profiles, which looks like an empty panel rather
    than a wrong path.
    """
    if os.name == "nt":
        base = os.environ.get("LOCALAPPDATA") or os.path.join(HOME, "AppData", "Local")
        return os.path.join(base, "hermes")
    return os.path.join(HOME, ".hermes")


HERMES_DIR = os.path.expanduser(os.environ.get("HERMES_HOME") or _default_hermes_dir())
HERMES_HOME = os.path.join(HERMES_DIR, "hermes-agent")
# --- agents ---------------------------------------------------------------
# One Hermes install can host several agents: the default profile, plus one per
# directory under profiles/. Each keeps its own state.db, so a panel pinned to
# the default silently shows a single agent's conversations and makes the rest
# look absent rather than unlisted.
def _agent_dbs() -> dict:
    """id -> state.db path. 'default' is this install; the rest are profiles.
    Only ids found here are ever opened, so a request cannot walk the disk."""
    found = {"default": STATE_DB}
    root = os.path.join(HERMES_DIR, "profiles")
    try:
        for name in sorted(os.listdir(root)):
            if name.startswith("."):
                continue
            candidate = os.path.join(root, name, "state.db")
            if os.path.isfile(candidate):
                found[name] = candidate
    except OSError:
        pass
    return found


def agent_db(agent_id: str) -> str:
    """Path for an agent id, falling back to this install."""
    return _agent_dbs().get(agent_id or "default", STATE_DB)


DEFAULT_AGENT = "default"

# Viewer-only mode: read transcripts straight from the databases and never touch a
# gateway. For a panel on a machine that does not run Hermes (docs screenshots, a
# read-only wall display), where dialling a gateway would only hang and fail.
NO_GATEWAY = os.environ.get("SERAMBI_NO_GATEWAY", "").strip() not in ("", "0", "false")

# The model catalogue comes from Hermes' own inventory — the same payload the
# CLI and desktop pickers use — so the list cannot drift from what the agent can
# actually run. It costs ~1s and hits disk caches, so it is cached per agent.
MODELS_TTL = 300
_MODELS: dict = {}
_MODELS_LOCK = threading.Lock()
_MODEL_SCRIPT = r"""
import json, sys
sys.path.insert(0, %(agent_dir)r)
from hermes_cli.inventory import load_picker_context, build_models_payload
d = build_models_payload(load_picker_context(), for_picker=True,
                         non_blocking_catalogs=True, pricing_cache_only=True)
rows = []
for p in (d.get("providers") or []):
    slug = p.get("slug") or p.get("name")
    for m in (p.get("models") or []):
        mid = m.get("id") if isinstance(m, dict) else m
        if not mid:
            continue
        rows.append({"provider": slug, "model": mid,
                     "label": (m.get("label") or mid) if isinstance(m, dict) else mid})
print(json.dumps({"current": {"provider": d.get("provider"), "model": d.get("model")},
                  "rows": rows}))
"""


def model_catalogue(agent: str) -> dict:
    """Available models for an agent, in its own profile's terms."""
    import subprocess
    now = time.time()
    with _MODELS_LOCK:
        hit = _MODELS.get(agent)
        if hit and now - hit[0] < MODELS_TTL:
            return hit[1]
    home = None if agent == DEFAULT_AGENT else os.path.dirname(agent_db(agent))
    env = {k: v for k, v in os.environ.items() if k != "PYTHONPATH"}
    if home:
        env["HERMES_HOME"] = home
    try:
        proc = subprocess.run([sys.executable, "-c", _MODEL_SCRIPT % {"agent_dir": HERMES_HOME}],
                              env=env, capture_output=True, text=True, timeout=60)
        line = (proc.stdout or "").strip().splitlines()
        data = json.loads(line[-1]) if line else {}
        if not data:
            return {"error": (proc.stderr or "no catalogue").strip().splitlines()[-1][:200]}
    except Exception as exc:
        return {"error": "%s: %s" % (type(exc).__name__, exc)}
    with _MODELS_LOCK:
        _MODELS[agent] = (now, data)
    return data


# Session-level thinking levels, the same tuple Hermes validates against.
EFFORTS = ("none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra")


def _config_path(agent: str) -> str:
    home = HERMES_DIR if agent == DEFAULT_AGENT else os.path.dirname(agent_db(agent))
    return os.path.join(home, "config.yaml")


def agent_defaults(agent: str) -> dict:
    """The agent's default model, read from its own config (model.default)."""
    try:
        from ruamel.yaml import YAML
        with open(_config_path(agent)) as fh:
            doc = YAML().load(fh) or {}
        model = doc.get("model") or {}
        agent_cfg = doc.get("agent") or {}
        return {"model": model.get("default"), "provider": model.get("provider"),
                # A session with no explicit level inherits this one, so the panel
                # can show what is actually in force instead of nothing.
                "effort": agent_cfg.get("reasoning_effort")}
    except Exception as exc:
        return {"error": "%s: %s" % (type(exc).__name__, exc)}


def set_agent_default(agent: str, model: str, provider: str | None) -> dict:
    """Change an agent's default model for NEW sessions.

    Round-tripped through ruamel so the file keeps its comments — this is a
    hand-maintained config, not a JSON blob to be flattened. A copy is kept
    beside it because a bad write here would cost the user their settings.
    """
    import shutil
    from ruamel.yaml import YAML
    path = _config_path(agent)
    yaml = YAML()
    try:
        with open(path) as fh:
            doc = yaml.load(fh) or {}
    except Exception as exc:
        return {"error": "%s: %s" % (type(exc).__name__, exc)}
    node = doc.get("model")
    if not isinstance(node, dict):
        doc["model"] = {}
        node = doc["model"]
    node["default"] = model
    if provider:
        node["provider"] = provider
    tmp = path + ".serambi.tmp"
    try:
        shutil.copy2(path, path + ".serambi.bak")
        with open(tmp, "w") as fh:
            yaml.dump(doc, fh)
        os.replace(tmp, path)
    except Exception as exc:
        try:
            os.unlink(tmp)
        except Exception:
            pass
        return {"error": "%s: %s" % (type(exc).__name__, exc)}
    return {"ok": True, "model": model, "provider": provider}


def session_model(sid: str, agent: str | None = None) -> str | None:
    """The model a session is recorded against, straight from its store."""
    row = session_record(sid, agent)
    return (row[0] or None) if row else None


def session_record(sid: str, agent: str | None = None):
    """(model, model_config) for a session, or None.

    One read serves both callers: the panel needs the model AND the provider it
    was recorded against, and asking the store twice for the same row is waste.
    """
    import sqlite3
    try:
        con = sqlite3.connect(f"file:{agent_db(agent)}?mode=ro", uri=True, timeout=4)
        try:
            return con.execute(
                "SELECT model, model_config FROM sessions WHERE id = ?", (sid,)).fetchone()
        finally:
            con.close()
    except Exception:
        return None


def session_identity(sid: str, agent: str | None = None) -> dict:
    """What the session runs, as provider + model, for a full identifier.

    Three sources, in order of authority: the provider frozen into the session's
    own model_config when it was created, the catalogue row that owns that model
    id, and finally the agent's configured default. Without this the panel can
    only say "asai/..." from the model string itself, which is wrong whenever a
    provider hands back a bare model name (deepseek-flash) or a local file path.
    """
    row = session_record(sid, agent)
    model = (row[0] or None) if row else None
    provider = None
    cfg = row[1] if row else None
    if cfg:
        try:
            doc = json.loads(cfg) if isinstance(cfg, str) else cfg
            if isinstance(doc, dict):
                provider = doc.get("provider")
                if not provider:
                    route = doc.get("_context_route")
                    if isinstance(route, dict):
                        provider = route.get("provider")
        except Exception:
            provider = None
    if not provider and model:
        try:
            cat = model_catalogue(agent or DEFAULT_AGENT)
            for r in (cat.get("rows") or []):
                if r.get("model") == model:
                    provider = r.get("provider")
                    break
        except Exception:
            provider = None
    if not provider:
        provider = (agent_defaults(agent or DEFAULT_AGENT) or {}).get("provider")
    return {"model": model, "provider": provider}


STATE_DB = os.path.expanduser(os.environ.get("SERAMBI_STATE_DB")
                              or os.path.join(HERMES_DIR, "state.db"))
BLOCKS_DIR = os.path.expanduser(
    os.environ.get("SERAMBI_BLOCKS_DIR")
    or os.path.join(HERMES_DIR, "plugin-data", "hermes-genui", "blocks"))

PORT = int(os.environ.get("SERAMBI_PORT") or os.environ.get("CHAT_UI_PORT") or "8791")
HOST = os.environ.get("SERAMBI_HOST") or os.environ.get("CHAT_UI_HOST") or "127.0.0.1"
MAX_QUOTE = 2000
SUB_QUEUE_MAX = 20000

# Inline-able media. A transcript says "MEDIA:/path/to/file"; the panel must be
# able to serve that path or the bubble is just a line of text.
MEDIA_TYPES = {
    ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
    ".gif": "image/gif", ".webp": "image/webp", ".svg": "image/svg+xml",
    ".bmp": "image/bmp", ".heic": "image/heic", ".avif": "image/avif",
    ".mp4": "video/mp4", ".mov": "video/quicktime", ".webm": "video/webm",
    ".mp3": "audio/mpeg", ".wav": "audio/wav", ".m4a": "audio/mp4",
    ".ogg": "audio/ogg", ".pdf": "application/pdf",
}
MEDIA_MAX_BYTES = 200 * 1024 * 1024

# The panel is an on-demand app: nothing should hold a process (and a gateway
# websocket) open while nobody is looking at it. The server exits itself once
# this many seconds pass with no request and no open stream. While a tab is
# open the 3s poll keeps it alive; close the window and it winds down.
# The panel is now published on the tailnet, so it must be reachable when you
# are away from home — an idle exit makes "open the app from anywhere" fail with
# no way to wake it remotely. 0 disables the reaper; set a positive number of
# seconds only if you want the on-demand behaviour back.
IDLE_EXIT_S = int(os.environ.get("SERAMBI_IDLE_EXIT_S", "0"))

# -- access control -------------------------------------------------------
# This panel can read every session, send prompts and answer approval cards, so
# a non-loopback client must present a token. Requests from the Mac itself are
# trusted; the token only gates the network.
TOKEN_PATH = os.path.join(DATA_DIR, ".access-token")
COOKIE_NAME = "awang_token"
COOKIE_MAX_AGE = 60 * 60 * 24 * 30


def load_token() -> str:
    tok = os.environ.get("CHAT_UI_TOKEN", "").strip()
    if tok:
        return tok
    try:
        with open(TOKEN_PATH) as fh:
            return fh.read().strip()
    except Exception:
        return ""


def ensure_token() -> str:
    tok = load_token()
    if tok:
        return tok
    tok = secrets.token_urlsafe(18)
    try:
        fd = os.open(TOKEN_PATH, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as fh:
            fh.write(tok + "\n")
    except Exception:
        pass
    return tok


def set_panel_token() -> str:
    """Populate the module-level gate value; called once from main()."""
    global PANEL_TOKEN
    PANEL_TOKEN = ensure_token()
    return PANEL_TOKEN


# Filled by set_panel_token(). Empty means "no network access is possible".
PANEL_TOKEN = ""

# Short-lived single-use codes, so a tablet can pair without typing a 24-char
# token. Minted on demand from the Mac (POST /api/pair, loopback only).
# 30 minutes, not 15: pairing on a second device is interrupt-driven (find the
# tablet, wake it, type a URL, wait for a cold tailnet start), and a code that
# expires mid-task reads as "wrong code" and sends the user round the loop
# again. Override with SERAMBI_PAIR_TTL when the window needs to be shorter.
def _pair_ttl() -> int:
    try:
        return max(60, int(os.environ.get("SERAMBI_PAIR_TTL", "1800")))
    except ValueError:
        return 1800


PAIR_TTL = _pair_ttl()
# A list, not a single slot. With one slot, minting a code silently killed any
# code already handed out, which looked to the person holding it like a wrong
# code -- and it is the obvious behaviour once two devices pair in one sitting.
_PAIR = {"codes": []}
_PAIR_LOCK = threading.Lock()
# A 6-digit code is 900k guesses wide and lives for 30 minutes: without a
# lockout a client on the same network could exhaust it well inside the window.
_PAIR_FAIL = {"count": 0, "until": 0.0}
PAIR_MAX_LIVE = 8

PAIR_FILE = os.path.join(DATA_DIR, "pair.json")


def _prune(now: float) -> None:
    _PAIR["codes"] = [c for c in _PAIR["codes"]
                      if float(c.get("expires") or 0) > now]


def _save_pair() -> None:
    """Persist live codes: a restart must not void a code already handed out."""
    try:
        tmp = PAIR_FILE + ".tmp"
        with open(tmp, "w") as fh:
            json.dump(_PAIR, fh)
        os.chmod(tmp, 0o600)
        os.replace(tmp, PAIR_FILE)
    except Exception:
        pass


def _load_pair() -> None:
    try:
        with open(PAIR_FILE) as fh:
            d = json.load(fh)
    except Exception:
        return
    if not isinstance(d, dict):
        return
    if isinstance(d.get("codes"), list):
        _PAIR["codes"] = [c for c in d["codes"] if isinstance(c, dict)]
    elif d.get("code"):                      # older single-slot file
        _PAIR["codes"] = [{"code": str(d["code"]),
                           "expires": float(d.get("expires") or 0)}]
    _prune(time.time())


def mint_pair_code() -> dict:
    code = str(secrets.randbelow(900000) + 100000)
    with _PAIR_LOCK:
        now = time.time()
        _prune(now)
        _PAIR["codes"].append({"code": code, "expires": now + PAIR_TTL})
        if len(_PAIR["codes"]) > PAIR_MAX_LIVE:
            _PAIR["codes"] = _PAIR["codes"][-PAIR_MAX_LIVE:]
        # Minting is loopback-only and privileged, so it clears a lockout: a fresh
        # code must not inherit a ban earned by earlier guesses.
        _PAIR_FAIL["count"] = 0
        _PAIR_FAIL["until"] = 0.0
        _save_pair()
    return {"code": code, "expires_in": PAIR_TTL}


def redeem_pair_code(code: str):
    """Trade a pairing code for access.

    Returns (ok, wait_seconds). wait_seconds > 0 means a lockout is in force and
    nothing — not even the right code — will be accepted until it expires, so the
    caller must say "too many attempts" rather than "wrong code". Reporting a
    lockout as a bad code is what makes a correct code look broken.
    """
    with _PAIR_LOCK:
        now = time.time()
        if now < _PAIR_FAIL["until"]:
            return False, max(1, int(round(_PAIR_FAIL["until"] - now)))
        _prune(now)
        hit = None
        if code:
            for c in _PAIR["codes"]:
                if secrets.compare_digest(code, str(c.get("code") or "")):
                    hit = c
                    break
        if hit is not None:         # single use: this code cannot be replayed
            _PAIR["codes"].remove(hit)
            _PAIR_FAIL["count"] = 0
            _PAIR_FAIL["until"] = 0.0
            _save_pair()
            return True, 0
        if code:                    # a real attempt, not a stray request
            _PAIR_FAIL["count"] += 1
            if _PAIR_FAIL["count"] >= 5:
                wait = min(300.0, 10.0 * (2 ** (_PAIR_FAIL["count"] - 5)))
                _PAIR_FAIL["until"] = now + wait
                return False, int(wait)
        return False, 0

_load_pair()

LAST_SEEN = time.time()
_OPEN_STREAMS = 0
_stream_lock = threading.Lock()


def touch() -> None:
    global LAST_SEEN
    LAST_SEEN = time.time()


def stream_opened() -> None:
    global _OPEN_STREAMS
    with _stream_lock:
        _OPEN_STREAMS += 1
    touch()


def stream_closed() -> None:
    global _OPEN_STREAMS
    with _stream_lock:
        _OPEN_STREAMS = max(0, _OPEN_STREAMS - 1)
    touch()


def idle_reaper() -> None:
    """Exit when the app has been closed for IDLE_EXIT_S (disabled at 0)."""
    if IDLE_EXIT_S <= 0:
        return
    while True:
        time.sleep(30)
        if _OPEN_STREAMS > 0:
            continue
        idle = time.time() - LAST_SEEN
        if idle >= IDLE_EXIT_S:
            sys.stderr.write(f"[chat-ui-gw] idle {int(idle)}s — exiting\n")
            try:
                BRIDGE.stop()
            except Exception:
                pass
            sys.stderr.flush()
            os._exit(0)

# hermes-genui writes one JSON array per rendered block set.
# BLOCKS_DIR is defined with the other paths at the top of the file.

sys.path.insert(0, HERMES_HOME)


def log_crash(exc_type, exc, tb) -> None:
    try:
        text = "".join(traceback.format_exception(exc_type, exc, tb))
        with open(os.path.join(DATA_DIR, "crash.log"), "a") as fh:
            fh.write(f"\n=== {time.strftime('%Y-%m-%d %H:%M:%S')} ===\n{text}")
    except Exception:
        pass
    try:
        sys.__stderr__.write(text)
    except Exception:
        pass


# --------------------------------------------------------------- gateway bridge
class Bridge:
    """Owns the one gateway client; fans frames out to any number of readers."""

    def __init__(self, home: str | None = None) -> None:
        # home: another agent's profile directory. None means this install.
        self.home = home
        self.loop = asyncio.new_event_loop()
        self.client = None
        self.subs: dict = {}
        self.subs_lock = threading.Lock()
        self.attached: set = set()
        self.attach_lock = threading.Lock()
        self.ready = threading.Event()
        self.last_error = None
        self.thread = threading.Thread(target=self._run, name="gateway-bridge", daemon=True)

    # -- lifecycle
    def start(self) -> None:
        self.thread.start()

    def _run(self) -> None:
        asyncio.set_event_loop(self.loop)
        while True:
            try:
                self.loop.run_until_complete(self._serve())
            except Exception as exc:
                self.last_error = f"{type(exc).__name__}: {exc}"
                log_crash(type(exc), exc, exc.__traceback__)
            self.ready.clear()
            self.client = None
            with self.attach_lock:
                # A fresh client holds no subscriptions; every session must be
                # resumed again before its frames flow to us.
                self.attached.clear()
            self._fail_all(f"gateway connection lost: {self.last_error}")
            time.sleep(2.0)

    async def _serve(self) -> None:
        from hermes_cli.gateway_client import connect_gateway

        # Another agent is a profile with its own home and its own gateway. The
        # client resolves that home from a context-local scope, so bind it in
        # this bridge's own thread — the default bridge keeps its own scope.
        token = None
        if self.home:
            try:
                from hermes_scope import push_state
                token = push_state(home=self.home)
            except Exception as exc:
                sys.stderr.write(f"[chat-ui-gw] scope bind failed for {self.home}: {exc}\n")
        try:
            async with connect_gateway() as client:
                self.client = client
                self.ready.set()
                sys.stderr.write("[chat-ui-gw] gateway attached\n")
                sys.stderr.flush()
                while True:
                    ev = await client.events.get()
                    if isinstance(ev, Exception):
                        raise RuntimeError(f"event stream error: {ev}")
                    params = ev.get("params") or {}
                    sid = params.get("session_id")
                    if not sid:
                        continue
                    self._fanout(sid, {
                        "kind": params.get("type"),
                        "payload": params.get("payload") or {},
                        "admission": params.get("admission_id"),
                        "generation": params.get("execution_generation"),
                    })
        finally:
            if token is not None:
                try:
                    from hermes_scope import pop_state
                    pop_state(token)
                except Exception:
                    pass

    # -- subscriptions
    def subscribe(self, sid: str) -> "queue.Queue":
        q: queue.Queue = queue.Queue(maxsize=SUB_QUEUE_MAX)
        with self.subs_lock:
            self.subs.setdefault(sid, set()).add(q)
        return q

    def unsubscribe(self, sid: str, q) -> None:
        with self.subs_lock:
            bucket = self.subs.get(sid)
            if bucket is not None:
                bucket.discard(q)
                if not bucket:
                    self.subs.pop(sid, None)

    def _fanout(self, sid: str, frame: dict) -> None:
        with self.subs_lock:
            targets = list(self.subs.get(sid) or ())
        for q in targets:
            try:
                q.put_nowait(frame)
            except queue.Full:
                pass

    def _fail_all(self, reason: str) -> None:
        with self.subs_lock:
            targets = [q for bucket in self.subs.values() for q in bucket]
        for q in targets:
            try:
                q.put_nowait({"kind": "bridge.error", "payload": {"error": reason}})
            except queue.Full:
                pass

    # -- calls
    def ensure_session(self, sid: str) -> None:
        """A gateway client receives frames ONLY for sessions it has resumed.

        Listening alone gets you an empty queue, which is precisely why the old
        panel could not see a turn it did not start.
        """
        with self.attach_lock:
            if sid in self.attached:
                return
        self.rpc("session.resume", session_id=sid, timeout=45)
        with self.attach_lock:
            self.attached.add(sid)

    def rpc(self, method: str, timeout: float = 60.0, **params):
        if not self.ready.wait(30):
            raise RuntimeError(f"gateway not ready ({self.last_error or 'connecting'})")
        fut = asyncio.run_coroutine_threadsafe(self.client.rpc(method, **params), self.loop)
        return fut.result(timeout)


BRIDGE = Bridge()

_BRIDGES = {DEFAULT_AGENT: BRIDGE}
_BRIDGE_LOCK = threading.Lock()


def bridge_for(agent: str) -> "Bridge":
    """The gateway client for an agent. Another agent is a profile directory
    with its own gateway; the client ensures that gateway exists, so a reply
    sent from here is delivered rather than silently dropped."""
    agent = agent or DEFAULT_AGENT
    with _BRIDGE_LOCK:
        bridge = _BRIDGES.get(agent)
        if bridge is None:
            home = None if agent == DEFAULT_AGENT else os.path.dirname(agent_db(agent))
            bridge = Bridge(home=home)
            bridge.start()
            _BRIDGES[agent] = bridge
        return bridge


# --------------------------------------------------------------------- helpers
def build_prompt(text: str, quote: dict | None) -> str:
    """Prefix the turn with the quoted bubble so 'it' has a referent."""
    if not quote or not (quote.get("text") or "").strip():
        return text
    who = "your reply" if quote.get("role") == "assistant" else "my earlier message"
    body = (quote["text"] or "").strip()
    if len(body) > MAX_QUOTE:
        body = body[:MAX_QUOTE].rstrip() + " …"
    quoted = "\n".join("> " + ln if ln.strip() else ">" for ln in body.splitlines())
    stamp = quote.get("at") or ""
    head = f"[Replying to {who}" + (f" at {stamp}" if stamp else "") + "]"
    if quote.get("partial"):
        head = head[:-1] + ", quoted excerpt]"
    return f"{head}\n{quoted}\n\n{text}"


def rows_to_messages(rows) -> list:
    """Gateway transcript rows -> the flat bubbles the UI paints."""
    out = []
    for r in rows or []:
        if r.get("role") not in ("user", "assistant"):
            continue
        content = r.get("content")
        if not isinstance(content, str) or not content.strip():
            continue
        meta = r.get("display_metadata")
        if isinstance(meta, dict) and meta.get("model_only"):
            continue
        ts = r.get("timestamp")
        out.append({
            "id": r.get("message_uid") or r.get("row_id") or str(uuid.uuid4())[:10],
            "role": r["role"],
            "text": content,
            "ts": ts,
            "at": time.strftime("%H:%M", time.localtime(float(ts))) if ts else "",
        })
    return out


def build_id() -> str:
    """Fingerprint of the served UI so a running page can notice new code.

    Without this a tablet keeps executing the page it loaded hours ago: a CSS
    or renderer change ships on disk and the user sees nothing until they force
    the app closed. Cheap stat, no caching needed.
    """
    try:
        st = os.stat(APP_PATH)
        return f"{int(st.st_mtime)}-{st.st_size}"
    except Exception:
        return "0"


def session_signature(session_id: str, agent: str | None = None):
    """Cheap change signal: does this session have new transcript rows?

    A session's turns can be driven by another surface (the desktop app, the
    CLI, a cron run) whose events never reach this gateway connection, so the
    panel has no way to know something changed. Counting rows is the cheapest
    honest answer.
    """
    path = agent_db(agent)
    import sqlite3

    con = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=4)
    try:
        row = con.execute(
            "SELECT COUNT(*), COALESCE(MAX(id), 0) FROM messages "
            "WHERE session_id = ? AND role IN ('user', 'assistant') "
            "AND COALESCE(content, '') <> ''",
            (session_id,),
        ).fetchone()
        return {"count": row[0], "last": row[1]}
    finally:
        con.close()


def session_live(session_id: str, agent: str | None = None) -> dict:
    """Is a turn running in this session, and what is it doing — from the DB.

    `session.resume(…)[running]` only answers for turns this gateway brokered.
    A turn started by the desktop app, the CLI, or another surface never appears
    there, which is exactly the case a viewer needs to see: the reader is told
    nothing is happening while the agent works.

    The store itself always knows. `session_turn_leases` holds one row per
    session with an active turn and an `expires_at` the holder keeps pushing
    forward (plus `last_activity_description` for what it is doing), so an
    expired lease is a crashed turn, not a running one — check both.
    """
    import sqlite3
    try:
        con = sqlite3.connect(f"file:{agent_db(agent)}?mode=ro", uri=True, timeout=4)
        try:
            now = time.time()
            row = con.execute(
                "SELECT holder, acquired_at, expires_at FROM session_turn_leases "
                "WHERE conversation_id = ?", (session_id,)).fetchone()
            if not row:
                return {"running": False}
            _, acquired, expires = row
            if not expires or expires <= now:
                return {"running": False}          # stale lease from a dead turn
            try:
                act = con.execute(
                    "SELECT last_activity_at, last_activity_description FROM sessions "
                    "WHERE id = ?", (session_id,)).fetchone()
            except Exception:
                act = None
            text = (act[1] or "") if act else ""
            return {"running": True,
                    "since": acquired or 0,
                    "elapsed_s": round(max(0.0, now - (acquired or now)), 1),
                    "activity": text,
                    # How long the holder last promised to keep the lease alive.
                    # When this runs out the turn has stalled or died, so the
                    # panel can say "no heartbeat" instead of spinning forever.
                    "beat_in_s": round(max(0.0, expires - now), 1)}
        finally:
            con.close()
    except Exception:
        return {"running": False}


def live_sessions(agent: str | None = None) -> dict:
    """Every session with an unexpired turn lease, for the sidebar."""
    import sqlite3
    out = {}
    try:
        con = sqlite3.connect(f"file:{agent_db(agent)}?mode=ro", uri=True, timeout=4)
        try:
            now = time.time()
            for cid, acquired, expires, text in con.execute(
                    "SELECT l.conversation_id, l.acquired_at, l.expires_at, "
                    "COALESCE(s.last_activity_description,'') "
                    "FROM session_turn_leases l "
                    "LEFT JOIN sessions s ON s.id = l.conversation_id "
                    "WHERE l.expires_at > ?", (now,)):
                out[cid] = {"since": acquired or 0,
                            "elapsed_s": round(max(0.0, now - (acquired or now)), 1),
                            "activity": text or "",
                            "beat_in_s": round(max(0.0, expires - now), 1)}
        finally:
            con.close()
    except Exception:
        pass
    return out


def session_history(session_id: str, limit: int = 4000,
                    agent: str | None = None) -> list:
    """The whole transcript, straight from state.db.

    The gateway's session.open returns a context-window slice (~250 rows on a
    long session), so a panel fed only by it silently shows a fraction of the
    conversation. state.db has every persisted message.
    """
    path = agent_db(agent)
    import sqlite3

    con = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=6)
    try:
        rows = con.execute(
            "SELECT id, role, content, timestamp FROM messages "
            "WHERE session_id = ? AND role IN ('user', 'assistant') "
            "AND COALESCE(content, '') <> '' "
            "ORDER BY id DESC LIMIT ?",
            (session_id, limit),
        ).fetchall()
    finally:
        con.close()

    out = []
    for rid, role, content, ts in reversed(rows):
        out.append({
            "id": f"m{rid}",
            "role": role,
            "text": content or "",
            "at": time.strftime("%H:%M", time.localtime(float(ts))) if ts else "",
        })
    return out


def db_sessions(limit: int = 300, cron_limit: int = 40,
                agent: str | None = None) -> list:
    """Every non-archived session, straight from state.db.

    `session.list` hides rows whose ending was untidy and appears to window by
    recency/state, which made perfectly resumable sessions (e.g. an orphan-reaped
    one) unfindable in the sidebar. The store has no such opinion.

    Cron runs are capped separately: they outnumber real conversations by an
    order of magnitude (341 vs 10 at the time of writing) and a single shared
    LIMIT silently pushed months-old conversations out of the list.
    """
    import sqlite3

    path = agent_db(agent)
    out = []
    base = """
        SELECT s.id, COALESCE(s.title,'') AS title, COALESCE(s.source,'') AS source,
               COALESCE(c.n,0) AS message_count,
               COALESCE(s.started_at,0) AS started_at,
               COALESCE(s.last_activity_at, s.started_at, 0) AS last_at,
               COALESCE(s.cwd,'') AS cwd
        FROM sessions s
        -- sessions.message_count is a denormalised column that goes stale
        -- (0 on a session with 45 real messages), so count the rows.
        LEFT JOIN (
            SELECT session_id, COUNT(*) AS n FROM messages
            WHERE role IN ('user','assistant') AND COALESCE(content,'') <> ''
            GROUP BY session_id
        ) c ON c.session_id = s.id
        WHERE COALESCE(s.archived,0)=0
          -- Internal runs are not conversations: they are what made the list
          -- unreadable. Same distinction INTERNAL_LISTING_SOURCES draws, plus
          -- subagents.
          AND s.source NOT IN ('oneshot','tool','kanban','subagent')
          -- An empty session is not a conversation either. The gateway client
          -- connection mints one per panel start (source 'acp', never titled,
          -- never messaged), so a sidebar of "Untitled / 0 msg" rows is noise.
          AND COALESCE(c.n,0) > 0
          {extra}
        ORDER BY COALESCE(s.last_activity_at, s.started_at, 0) DESC
        LIMIT ?
    """
    try:
        con = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=4)
        con.row_factory = sqlite3.Row
        rows = list(con.execute(base.format(extra="AND s.source <> 'cron'"), (limit,)))
        rows += list(con.execute(base.format(extra="AND s.source = 'cron'"), (cron_limit,)))
        con.close()
        for r in rows:
            source = r["source"] or "cli"
            out.append({
                "id": r["id"],
                "title": r["title"] or "(untitled)",
                "source": source,
                "count": r["message_count"],
                "started_at": r["started_at"],
                "last_active": r["last_at"],
                "cwd": r["cwd"],
                "running": False,
                "group": "cron" if source == "cron" else "session",
            })
    except Exception as exc:
        sys.stderr.write(f"[chat-ui-gw] db session list failed: {exc}\n")
    return out


def tool_preview(name: str, args) -> str:
    """Human-readable argument line for a tool call, as the CLI prints it."""
    try:
        from agent.display import build_tool_preview

        return build_tool_preview(name, args or {}, max_len=90) or ""
    except Exception:
        try:
            return json.dumps(args or {}, default=str)[:90]
        except Exception:
            return ""


def tool_emoji(name: str) -> str:
    try:
        from agent.display import get_tool_emoji

        return get_tool_emoji(name)
    except Exception:
        return "•"


def safe_media(path: str):
    """Resolve a MEDIA: target, refusing anything outside $HOME or not inline-able."""
    try:
        real = os.path.realpath(path)
    except Exception:
        return None
    home = os.path.realpath(HOME)
    if not (real == home or real.startswith(home + os.sep)):
        return None                      # never serve outside the user's home
    if not os.path.isfile(real):
        return None
    if os.path.splitext(real)[1].lower() not in MEDIA_TYPES:
        return None
    try:
        if os.path.getsize(real) > MEDIA_MAX_BYTES:
            return None
    except Exception:
        return None
    return real


def read_blocks(block_id: str):
    """One genui block set by id. Ids are hex; nothing else is ever resolvable."""
    import re

    if not re.fullmatch(r"[0-9a-fA-F]{4,32}", block_id or ""):
        return None
    path = os.path.join(BLOCKS_DIR, block_id.lower() + ".json")
    try:
        real = os.path.realpath(path)
        if not real.startswith(os.path.realpath(BLOCKS_DIR) + os.sep):
            return None
        with open(real) as fh:
            return json.load(fh)
    except Exception:
        return None


def brief_prompt(p: dict) -> dict:
    """A pending approval/clarify, flattened for the UI."""
    kind = "clarify" if str(p.get("kind") or "").lower() == "clarify" else "approval"
    return {
        "kind": kind,
        "prompt_id": p.get("prompt_id"),
        "question": p.get("question") or p.get("description") or "Approval required",
        "command": p.get("command") or "",
        "choices": p.get("choices") or (["once", "session", "always", "deny"] if kind == "approval" else []),
        "generation": p.get("execution_generation"),
    }


def snapshot_brief(snap: dict) -> dict:
    return {
        "session_id": snap.get("stored_session_id") or snap.get("session_id"),
        "running": bool(snap.get("running")),
        "pending": len(snap.get("pending") or []),
        "prompts": [brief_prompt(p) for p in (snap.get("prompts") or []) if p.get("prompt_id")],
        "messages": rows_to_messages(snap.get("messages")),
    }


# ------------------------------------------------------------------------ http
class Handler(BaseHTTPRequestHandler):
    server_version = "AwangChatGW/1.0"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        client = self.headers.get("X-Forwarded-For") or self.client_address[0]
        ts = time.strftime("%H:%M:%S")
        # Record the Host too: name/port/IP are three different entry points to
        # this panel (tailscale serve :80, the raw-TCP forward, the LAN IP), and
        # without it a log line cannot say which one a device actually used.
        host = self.headers.get("Host") or "-"
        # NEVER write a credential to the log. The `?t=` grant and any password
        # in a query string are the keys to this panel; this file is a plain
        # text file that outlives the session, gets tailed, and may be copied
        # into a report. Redact at the single point where the path is written.
        line = (fmt % args)
        line = re.sub(r"([?&]t=)[^&\s\"]+", r"\1<redacted>", line)
        line = re.sub(r"([?&](?:password|token|code)=)[^&\s\"]+", r"\1<redacted>", line)
        sys.stderr.write(f"[chat-ui-gw] {ts} {client} host={host} " + line + "\n")

    # -- plumbing
    def _json(self, obj, code=200):
        body = json.dumps(obj).encode()
        # /api/open carries an entire session (hundreds of KB on a long chat).
        # Over a reduced-MTU tailnet path an uncompressed body that size can
        # stall mid-transfer and the client just sits there. Compress when the
        # client says it can take it.
        encoding = ""
        if len(body) > 1024 and "gzip" in (self.headers.get("Accept-Encoding") or "").lower():
            body = gzip.compress(body, 6)
            encoding = "gzip"
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        if encoding:
            self.send_header("Content-Encoding", encoding)
            self.send_header("Vary", "Accept-Encoding")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _read_json(self) -> dict:
        n = int(self.headers.get("Content-Length") or 0)
        if not n:
            return {}
        try:
            return json.loads(self.rfile.read(n) or b"{}")
        except Exception:
            return {}

    # -- access control
    def _is_local(self) -> bool:
        # A reverse proxy in front (tailscale serve) connects from 127.0.0.1, so
        # trusting the socket address would silently exempt every tailnet device
        # from the token gate. If the request was forwarded, it is not local.
        if self.headers.get("X-Forwarded-For"):
            return False
        try:
            if self.client_address[0] not in ("127.0.0.1", "::1", "::ffff:127.0.0.1"):
                return False
        except Exception:
            return False
        # `tailscale serve --tcp` forwards raw TCP, so the connection really does
        # come from loopback and carries no X-Forwarded-For — but it keeps the
        # client's Host header. A loopback connection naming a tailnet address is
        # therefore a forwarded remote request and must face the token gate.
        host = (self.headers.get("Host") or "").strip()
        if host.startswith("["):
            host = host[1:].split("]")[0]
        else:
            host = host.split(":")[0]
        host = host.lower()
        return host in ("", "127.0.0.1", "localhost", "::1")

    def _cookie_token(self) -> str:
        for part in (self.headers.get("Cookie") or "").split(";"):
            k, _, v = part.strip().partition("=")
            if k == COOKIE_NAME:
                return v
        return ""

    def _authorized(self) -> bool:
        if self._is_local():
            return True          # the Mac itself is trusted
        if not PANEL_TOKEN:
            return False         # no token configured: nobody off-box gets in
        got = self._cookie_token()
        return bool(got) and secrets.compare_digest(got, PANEL_TOKEN)

    def _grant(self, value: str) -> bool:
        """Accept the long-lived token or a live pairing code."""
        if not value:
            return False
        if PANEL_TOKEN and secrets.compare_digest(value, PANEL_TOKEN):
            return True
        ok, _ = redeem_pair_code(value)
        return ok

    def _login_page(self, error: str = "") -> None:
        token_path = html.escape(os.path.join(DATA_DIR, ".access-token"))
        msg = ('<p class=err>' + html.escape(error) + '</p>' if error
               else '<p>On the Mac run <code>serambi --pair</code> for a 6-digit code.<br>'
                    'Or use the token in <code>' + token_path + '</code></p>')
        body = ("""<!doctype html><meta charset=utf-8>
<meta name=viewport content="width=device-width,initial-scale=1">
<title>Serambi</title>
<style>body{font:15px -apple-system,system-ui;display:grid;place-items:center;height:100vh;margin:0;background:#111;color:#eee}
form{display:flex;flex-wrap:wrap;gap:8px;justify-content:center}
input{padding:11px 13px;border-radius:10px;border:1px solid #444;background:#1b1b1b;color:#eee;font:inherit;width:min(70vw,300px)}
button{padding:11px 18px;border-radius:10px;border:0;background:#4f7cff;color:#fff;font:inherit;font-weight:600;cursor:pointer}
p{opacity:.55;font-size:13px;max-width:430px;text-align:center;line-height:1.5}
p.err{opacity:1;color:#ff6b6b;font-weight:600}</style>
<h3>Serambi</h3>
<form method=get action=/><input name=t placeholder="pairing code or access token" autocomplete=off autocapitalize=off spellcheck=false autofocus><button>Unlock</button></form>
""" + msg).encode()
        self.send_response(401)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _sse_open(self):
        # HTTP/1.1 with no Content-Length means the reader never sees EOF unless
        # the connection closes — which left the Send button disabled after the
        # turn had already finished. Close as soon as the pump returns.
        self.close_connection = True
        self._is_sse = True
        stream_opened()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.send_header("X-Accel-Buffering", "no")
        self.end_headers()

    def finish(self):
        # A live stream means a viewer is watching: never let the reaper fire.
        try:
            if getattr(self, "_is_sse", False):
                self._is_sse = False
                stream_closed()
        except Exception:
            pass
        try:
            super().finish()
        except Exception:
            pass

    def _sse(self, obj) -> None:
        self.wfile.write(b"data: " + json.dumps(obj).encode() + b"\n\n")
        self.wfile.flush()

    # -- GET
    def do_GET(self):
        touch()
        url = urlparse(self.path)
        path = url.path
        if path == "/favicon.ico":
            self.send_response(204)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        # Liveness must be readable without a credential: the native shell probes
        # it before loading, and behind the auth gate it answers 401 — which the
        # app cannot tell apart from "server asleep". No data is exposed.
        if path == "/api/health":
            self._json({"ready": BRIDGE.ready.is_set(), "build": build_id()})
            return
        # A token or pairing code in the URL is traded for a cookie and stripped
        # from the address bar, so it does not linger in history or screenshots.
        tok = (parse_qs(url.query).get("t") or [""])[0]
        if tok and not self._is_local() and self._grant(tok):
            self.send_response(303)
            self.send_header("Location", path or "/")
            self.send_header("Set-Cookie",
                             f"{COOKIE_NAME}={PANEL_TOKEN}; Path=/; "
                             f"Max-Age={COOKIE_MAX_AGE}; SameSite=Lax; HttpOnly")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if not self._authorized():
            # A rejected code must SAY so: silently re-rendering the same page is
            # indistinguishable from the button doing nothing.
            self._login_page(
                "That code was wrong, already used, or older than 30 minutes. "
                "Run <code>serambi --pair</code> on the Mac for a new one."
                if tok else "")
            return
        if path == "/" or path == "/index.html":
            try:
                with open(APP_PATH, "rb") as fh:
                    body = fh.read()
            except Exception as exc:                       # noqa: BLE001
                self._json({"error": f"app_gw.html missing: {exc}"}, 500)
                return
            # The page is a large single body, and the script that boots the app
            # is at its very end: if the transfer stalls, nothing runs and the
            # tab sits on "loading" forever. Two things keep that from happening
            # over a proxy (tailscale serve) on a reduced-MTU tailnet path:
            #   1. gzip — 79 KB of markup is ~22 KB on the wire.
            #   2. Connection: close — a keep-alive body this size can leave the
            #      proxy waiting for more and the browser never sees the end.
            enc_hdr = (self.headers.get("Accept-Encoding") or "").lower()
            encoding = ""
            if "gzip" in enc_hdr:
                body = gzip.compress(body, 6)
                encoding = "gzip"
            sys.stderr.write(f"[chat-ui-gw] page send: {len(body)}B enc={encoding or 'none'} "
                             f"ae={enc_hdr[:40]!r}\n")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "close")
            if encoding:
                self.send_header("Content-Encoding", encoding)
                self.send_header("Vary", "Accept-Encoding")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            self.wfile.flush()
            self.close_connection = True
            return
        if path == "/Serambi.apk":
            # Default to the APK this checkout builds. SERAMBI_APK lets a release
            # download be served instead, and keeps the path out of the code.
            apk = os.path.expanduser(
                os.environ.get("SERAMBI_APK")
                or os.path.join(APP_DIR, "android", "out", "Serambi.apk"))
            if not os.path.isfile(apk):
                self._json({"error": "not built"}, 404)
                return
            with open(apk, "rb") as fh:
                body = fh.read()
            self.send_response(200)
            self.send_header("Content-Type", "application/vnd.android.package-archive")
            self.send_header("Content-Disposition", 'attachment; filename="Serambi.apk"')
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path in ("/manifest.webmanifest", "/sw.js") or path.startswith("/icons/"):
            # Static assets for "Add to Home Screen". Confined to BASE.
            full = os.path.realpath(os.path.join(APP_DIR, path.lstrip("/")))
            if not full.startswith(os.path.realpath(APP_DIR) + os.sep) or not os.path.isfile(full):
                self._json({"error": "not found"}, 404)
                return
            ctype = {".png": "image/png", ".webmanifest": "application/manifest+json",
                     ".js": "application/javascript"}.get(
                         os.path.splitext(full)[1].lower(), "application/octet-stream")
            with open(full, "rb") as fh:
                body = fh.read()
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            self.wfile.write(body)
            return
        if path == "/api/sig":
            q = parse_qs(urlparse(self.path).query)
            sid = (q.get("session") or [""])[0]
            if not sid:
                self._json({"error": "session required"}, 400)
                return
            try:
                agent = (q.get("agent") or [DEFAULT_AGENT])[0]
                # One poll answers both questions the panel needs: has the
                # transcript changed, and is a turn running right now. Folding
                # live state in here keeps the phone on one request per tick.
                self._json(dict(session_signature(sid, agent), session_id=sid,
                                live=session_live(sid, agent), build=build_id()))
            except Exception as exc:
                self._json({"error": str(exc)}, 500)
            return
        if path == "/api/blocks":
            q = parse_qs(urlparse(self.path).query)
            bid = (q.get("id") or [""])[0]
            data = read_blocks(bid)
            if data is None:
                self._json({"error": "no such block"}, 404)
                return
            self._json({"id": bid, "blocks": data})
            return
        if path == "/api/media":
            q = parse_qs(urlparse(self.path).query)
            target = (q.get("path") or [""])[0]
            real = safe_media(target)
            if not real:
                self._json({"error": "not allowed"}, 403)
                return
            try:
                size = os.path.getsize(real)
                fh = open(real, "rb")
            except Exception as exc:
                self._json({"error": str(exc)}, 404)
                return
            self.send_response(200)
            self.send_header("Content-Type", MEDIA_TYPES[os.path.splitext(real)[1].lower()])
            self.send_header("Content-Length", str(size))
            self.send_header("Cache-Control", "private, max-age=600")
            self.end_headers()
            try:
                while True:
                    chunk = fh.read(65536)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                fh.close()
            return
        if path == "/api/models":
            q = parse_qs(urlparse(self.path).query)
            agent = (q.get("agent") or [DEFAULT_AGENT])[0]
            data = dict(model_catalogue(agent))
            data["default"] = agent_defaults(agent)
            data["efforts"] = list(EFFORTS)
            self._json(data)
            return
        if path == "/api/agents":
            import sqlite3 as _sq
            out = []
            for aid, dbp in _agent_dbs().items():
                n, last = 0, None
                try:
                    con = _sq.connect(f"file:{dbp}?mode=ro", uri=True, timeout=4)
                    try:
                        row = con.execute(
                            "SELECT COUNT(*), MAX(COALESCE(last_activity_at, started_at)) "
                            "FROM sessions WHERE COALESCE(archived,0)=0").fetchone()
                        n, last = (row[0] or 0), row[1]
                    finally:
                        con.close()
                except Exception:
                    pass
                out.append({"id": aid, "label": aid, "sessions": n, "last": last,
                            # Sending runs through this install's gateway, which
                            # speaks for one agent. Pretending otherwise would put
                            # a composer in front of a mailbox nobody reads.
                            "can_send": True})
            out.sort(key=lambda a: (a["id"] != DEFAULT_AGENT, -(a["last"] or 0)))
            self._json({"agents": out, "default": DEFAULT_AGENT})
            return
        if path == "/api/sessions":
            qa = parse_qs(urlparse(self.path).query)
            agent = (qa.get("agent") or [DEFAULT_AGENT])[0]
            rows = db_sessions(agent=agent)
            live = {}
            if agent == DEFAULT_AGENT and not NO_GATEWAY:
                try:
                    res = BRIDGE.rpc("session.list", limit=200, include_hidden=True)
                    for s in (res or {}).get("sessions") or []:
                        sid = s.get("session_id") or s.get("id")
                        if sid:
                            live[sid] = s
                except Exception as exc:
                    # The DB list stands on its own; the gateway adds only live state.
                    sys.stderr.write(f"[chat-ui-gw] live session list failed: {exc}\n")
            leased = live_sessions(agent)
            seen = set()
            for r in rows:
                g = live.get(r["id"]) or {}
                lease = leased.get(r["id"]) or {}
                # A lease proves a turn is alive even when this gateway did not
                # broker it (started from the desktop, the CLI, a cron run).
                r["running"] = bool(g.get("running")) or bool(lease)
                if lease:
                    r["live"] = lease
                seen.add(r["id"])
            for sid, s in live.items():
                if sid in seen:
                    continue
                rows.append({
                    "id": sid,
                    "title": s.get("title") or "(untitled)",
                    "source": s.get("source") or "",
                    "count": s.get("message_count") or 0,
                    "running": bool(s.get("running")),
                    "started_at": s.get("started_at"),
                    "last_active": s.get("last_active") or s.get("started_at"),
                    "cwd": "",
                })
            self._json({"sessions": rows})
            return
        if path == "/api/stream":
            self._handle_stream(parse_qs(urlparse(self.path).query))
            return
        self._json({"error": "not found"}, 404)

    # -- POST
    def do_POST(self):
        touch()
        path = urlparse(self.path).path
        # Trading a pairing code for the long-lived token happens BEFORE the
        # auth gate: the code itself is the credential, and the native shell
        # stores the token so it never has to ask again.
        if path == "/api/pair/redeem":
            body = self._read_json()
            code = str(body.get("code") or "").strip()
            src = self.headers.get("X-Forwarded-For") or self.client_address[0]
            shown = (code[:2] + "\u2026" + code[-1:]) if len(code) >= 3 else "(empty)"
            ok, wait = redeem_pair_code(code)
            sys.stderr.write("[chat-ui-gw] pair try from %s code=%s -> %s\n"
                             % (src, shown, "ok" if ok else ("locked %ds" % wait if wait else "bad")))
            if ok:
                self._json({"token": PANEL_TOKEN})
            elif wait:
                self._json({"error": "too many attempts — try again in %d seconds" % wait,
                            "retry_after": wait}, 429)
            else:
                self._json({"error": "invalid or expired code"}, 401)
            return
        if not self._authorized():
            self._json({"error": "unauthorized"}, 401)
            return
        if path == "/api/pair":
            if not self._is_local():
                self._json({"error": "loopback only"}, 403)
                return
            self._json(mint_pair_code())
            return
        if path == "/api/default_model":
            body = self._read_json()
            model = (body.get("model") or "").strip()
            agent = str(body.get("agent") or DEFAULT_AGENT)
            provider = (body.get("provider") or "").strip() or None
            if not model:
                self._json({"error": "model required"}, 400)
                return
            res = set_agent_default(agent, model, provider)
            self._json(res, 200 if res.get("ok") else 500)
            return
        if path == "/api/reasoning":
            body = self._read_json()
            sid = (body.get("session_id") or "").strip()
            effort = (body.get("effort") or "").strip().lower()
            agent = str(body.get("agent") or DEFAULT_AGENT)
            if NO_GATEWAY:
                self._json({"error": "viewer-only panel: it has no gateway"}, 409)
                return
            if not sid or effort not in EFFORTS:
                self._json({"error": "session_id and a valid effort required"}, 400)
                return
            bridge = bridge_for(agent)
            if not bridge.ready.wait(timeout=60):
                self._json({"error": "no gateway for agent '%s'" % agent}, 503)
                return
            try:
                # A policy mutation: the owner refuses it without the generation.
                snap = bridge.rpc("session.resume", session_id=sid)
                bridge.rpc("session.mutate", session_id=sid, request_id=uuid.uuid4().hex,
                           expected_revision=snap.get("revision"),
                           expected_generation=snap.get("execution_generation"),
                           operation="reasoning", payload={"effort": effort})
            except Exception as exc:
                self._json({"error": "%s: %s" % (type(exc).__name__, exc)}, 502)
                return
            self._json({"ok": True, "effort": effort})
            return
        if path == "/api/model":
            body = self._read_json()
            sid = (body.get("session_id") or "").strip()
            model = (body.get("model") or "").strip()
            agent = str(body.get("agent") or DEFAULT_AGENT)
            provider = (body.get("provider") or "").strip() or None
            confirm = body.get("confirm")
            if not sid or not model:
                self._json({"error": "session_id and model required"}, 400)
                return
            bridge = bridge_for(agent)
            if not bridge.ready.wait(timeout=60):
                self._json({"error": "no gateway for agent '%s'" % agent}, 503)
                return
            try:
                # The gateway fences mutations against the revision it observes, so
                # a concurrent turn cannot be overrun by a stale model change.
                snap = bridge.rpc("session.resume", session_id=sid)
                fence = dict(session_id=sid, operation="model",
                             expected_revision=snap.get("revision"),
                             expected_generation=snap.get("execution_generation"))
                payload = {"model": model}
                if provider:
                    payload["provider"] = provider
                if confirm:
                    payload["confirm"] = confirm
                res = bridge.rpc("session.mutate", request_id=uuid.uuid4().hex,
                                 payload=payload, **fence) or {}
            except Exception as exc:
                self._json({"error": "%s: %s" % (type(exc).__name__, exc)}, 502)
                return
            if res.get("status") == "confirmation_required":
                # The owner wants this change confirmed explicitly. Hand the token
                # back rather than auto-accepting a cost change on their behalf.
                self._json({"needs_confirm": True, "confirm": res.get("confirm"),
                            "reason": res.get("reason") or res.get("message") or ""}, 200)
                return
            self._json({"ok": True, "model": model, "provider": provider})
            return
        if path == "/api/open":
            body = self._read_json()
            sid = body.get("session_id")
            agent = str(body.get("agent") or DEFAULT_AGENT)
            if not sid:
                self._json({"error": "session_id required"}, 400)
                return
            if NO_GATEWAY or agent != DEFAULT_AGENT:
                # Nothing can resume a session on an agent this gateway does not
                # speak for, so serve the transcript straight out of that agent's
                # own state.db and say plainly that it is read-only.
                try:
                    hist = session_history(sid, agent=agent)
                except Exception as exc:
                    self._json({"error": str(exc)}, 500)
                    return
                if not hist:
                    self._json({"error": "no messages in that session"}, 404)
                    return
                who = session_identity(sid, agent)
                self._json({"session_id": sid, "messages": hist, "history": "full",
                            "title": None, "read_only": True,
                            "model": who["model"], "provider": who["provider"]})
                return
            try:
                snap = BRIDGE.rpc("session.resume", session_id=sid)
            except Exception as exc:
                self._json({"error": f"{type(exc).__name__}: {exc}"}, 502)
                return
            brief = snapshot_brief(snap)
            brief["title"] = ((snap.get("info") or {}).get("title")
                              if isinstance(snap.get("info"), dict) else None)
            # session.resume hands back a context-window slice. When state.db
            # holds more of the conversation, that is the truer transcript.
            try:
                hist = session_history(sid)
                if len(hist) > len(brief.get("messages") or []):
                    brief["messages"] = hist
                    brief["history"] = "full"
                else:
                    brief["history"] = "snapshot"
            except Exception:
                brief["history"] = "snapshot"
            # What the session is recorded against, so the picker opens on the
            # truth rather than on the agent's default.
            _who = session_identity(sid, agent)
            brief.setdefault("model", _who["model"])
            brief.setdefault("provider", _who["provider"])
            _info = snap.get("info") if isinstance(snap.get("info"), dict) else {}
            brief["reasoning"] = _info.get("reasoning_effort")
            # The gateway says "not running" for a turn it did not broker;
            # the lease does not.
            _live = session_live(sid, agent)
            if _live.get("running"):
                brief["running"] = True
                brief["live"] = _live
            self._json(brief)
            return
        if path == "/api/history":
            q = parse_qs(urlparse(self.path).query)
            sid = (q.get("session") or [""])[0]
            agent = (q.get("agent") or [DEFAULT_AGENT])[0]
            if not sid:
                self._json({"error": "session required"}, 400)
                return
            try:
                self._json({"session_id": sid,
                            "messages": session_history(sid, agent=agent)})
            except Exception as exc:
                self._json({"error": str(exc)}, 500)
            return
        if path == "/api/respond":
            body = self._read_json()
            sid = body.get("session_id")
            pid = body.get("prompt_id")
            kind = (body.get("kind") or "approval").strip().lower()
            generation = body.get("generation") or body.get("execution_generation")
            if not sid or not pid:
                self._json({"error": "session_id and prompt_id required"}, 400)
                return
            try:
                if kind == "clarify":
                    res = BRIDGE.rpc("clarify.respond", session_id=sid,
                                     execution_generation=generation, prompt_id=pid,
                                     answer=str(body.get("answer") or ""))
                else:
                    res = BRIDGE.rpc("approval.respond", session_id=sid,
                                     execution_generation=generation, prompt_id=pid,
                                     choice=str(body.get("choice") or "once"))
                self._json({"ok": True, "result": res})
            except Exception as exc:
                self._json({"error": f"{type(exc).__name__}: {exc}"}, 502)
            return
        if path == "/api/new_session":
            # A new chat: mint a live session on the gateway for this agent. The
            # gateway builds the agent on the first prompt; the row appears in the
            # store with that prompt. cwd/title are optional.
            body = self._read_json()
            agent = str(body.get("agent") or DEFAULT_AGENT)
            if NO_GATEWAY:
                self._json({"error": "viewer-only panel: it has no gateway to create sessions"}, 409)
                return
            bridge = bridge_for(agent)
            if not bridge.ready.wait(timeout=60):
                self._json({"error": "no gateway for agent '%s'" % agent}, 503)
                return
            # No `source` here: this gateway rejects the key with 4001 invalid_params
            # (fields: ["source"]) and stamps the session source itself. A bare
            # session.create is the form that works — verified against the live
            # gateway: `session.create` with {} returns a session_id.
            params = {}
            if body.get("cwd"):
                params["cwd"] = str(body["cwd"])
            if body.get("title"):
                params["title"] = str(body["title"])
            try:
                res = bridge.rpc("session.create", **params) or {}
            except Exception as exc:
                self._json({"error": "%s: %s" % (type(exc).__name__, exc)}, 502)
                return
            sid = res.get("session_id") or res.get("stored_session_id")
            self._json({"ok": bool(sid), "session_id": sid, "agent": agent})
            return
        if path == "/api/slash":
            # Slash-command completion for the composer: the gateway's own
            # completer, so the list cannot drift from what the agent accepts.
            body = self._read_json()
            agent = str(body.get("agent") or DEFAULT_AGENT)
            text = str(body.get("text") or "")
            sid = str(body.get("session_id") or "")
            if NO_GATEWAY:
                self._json({"items": []})
                return
            bridge = bridge_for(agent)
            if not bridge.ready.wait(timeout=20):
                self._json({"items": []})
                return
            params = {"text": text}
            if sid:
                params["session_id"] = sid
            try:
                res = bridge.rpc("complete.slash", **params) or {}
            except Exception as exc:
                self._json({"items": [], "error": "%s: %s" % (type(exc).__name__, exc)}, 502)
                return
            self._json({"items": (res.get("items") or [])[:60]})
            return
        if path == "/api/slash_exec":
            # Execute a slash command against the session's slash worker, then
            # hand the text back. prompt.submit does NOT dispatch "/..." itself,
            # so anything that begins with a slash has to come through here.
            body = self._read_json()
            agent = str(body.get("agent") or DEFAULT_AGENT)
            sid = str(body.get("session_id") or "").strip()
            cmd = str(body.get("command") or "").strip()
            if NO_GATEWAY:
                self._json({"error": "viewer-only panel: no gateway"}, 409)
                return
            if not sid or not cmd.startswith("/"):
                self._json({"error": "session_id and a /command required"}, 400)
                return
            bridge = bridge_for(agent)
            if not bridge.ready.wait(timeout=30):
                self._json({"error": "no gateway for agent '%s'" % agent}, 503)
                return
            try:
                res = bridge.rpc("slash.exec", session_id=sid, command=cmd) or {}
            except Exception as exc:
                msg = str(exc)
                if "unsupported" in msg.lower():
                    self._json({"error": msg, "unsupported": True}, 400)
                else:
                    self._json({"error": "%s: %s" % (type(exc).__name__, exc)}, 502)
                return
            out = res.get("output") or res.get("display") or ""
            if res.get("type") in ("send", "prefill") and res.get("message"):
                out = out or res["message"]
            self._json({"ok": True, "output": out, "type": res.get("type"),
                        "warning": res.get("warning")})
            return
        if path == "/api/send":
            self._handle_send()
            return
        if path == "/api/interrupt":
            body = self._read_json()
            try:
                BRIDGE.rpc("session.interrupt", session_id=body.get("session_id"),
                           execution_generation=body.get("generation"))
                self._json({"ok": True})
            except Exception as exc:
                self._json({"error": f"{type(exc).__name__}: {exc}"}, 502)
            return
        self._json({"error": "not found"}, 404)

    # -- live relay: any number of viewers, incl. this tab re-joining
    def _handle_stream(self, qs):
        sid = (qs.get("session") or [""])[0]
        if not sid:
            self._json({"error": "session required"}, 400)
            return
        sub = BRIDGE.subscribe(sid)
        try:
            BRIDGE.ensure_session(sid)   # subscribe on the gateway as well
            self._sse_open()
            self._sse({"event": "hello", "session": sid})
            self._pump(sub, sid, None, None)
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as exc:
            try:
                self._sse({"event": "error", "error": f"{type(exc).__name__}: {exc}"})
            except Exception:
                pass
        finally:
            BRIDGE.unsubscribe(sid, sub)

    def _pump(self, sub, sid, admission, deadline_s):
        """Relay frames until the turn settles. admission=None relays everything."""
        deadline = time.time() + deadline_s if deadline_s else None
        idle_pings = 0
        while True:
            if deadline and time.time() > deadline:
                self._sse({"event": "timeout"})
                return
            try:
                frame = sub.get(timeout=5)
            except queue.Empty:
                idle_pings += 1
                if idle_pings % 6 == 0:
                    self.wfile.write(b": ping\n\n")
                    self.wfile.flush()
                continue
            kind = frame.get("kind")
            payload = frame.get("payload") or {}
            own = frame.get("admission")
            if kind == "bridge.error":
                self._sse({"event": "error", "error": payload.get("error")})
                return
            if kind in ("approval.request", "clarify.request"):
                # Session-blocking: it must reach EVERY viewer regardless of
                # admission, or the turn stays wedged waiting for an answer.
                self._sse({"event": "needs_input", **brief_prompt({
                    **payload,
                    "kind": "clarify" if kind == "clarify.request" else "approval",
                    "execution_generation": frame.get("generation")
                    or payload.get("execution_generation"),
                })})
                continue
            if admission and own and own != admission:
                continue          # another viewer's turn on the same session
            if kind == "message.delta":
                text = payload.get("text") or payload.get("delta") or payload.get("content") or ""
                if text:
                    self._sse({"event": "delta", "text": text, "admission": own})
            elif kind == "message.complete":
                text = payload.get("text") or payload.get("content") or ""
                self._sse({"event": "done", "text": text, "admission": own,
                           "status": payload.get("status")})
                return
            elif kind in ("reasoning.delta", "thinking.delta"):
                text = payload.get("text") or ""
                if text:
                    self._sse({"event": "reasoning", "text": text})
            elif kind == "agent.step":
                self._sse({"event": "step", "n": payload.get("iteration")})
            elif kind == "tool.generating":
                self._sse({"event": "toolgen", "tool": payload.get("name") or "tool"})
            elif kind in ("tool.start", "tool.complete"):
                name = payload.get("tool_name") or payload.get("name") or "tool"
                # `context` is the owner's own one-line summary ("echo hi"); prefer it.
                preview = payload.get("context") or tool_preview(name, payload.get("args"))
                self._sse({
                    "event": "tool",
                    "tool": name,
                    "emoji": tool_emoji(name),
                    "preview": preview or "",
                    "id": payload.get("tool_call_id") or payload.get("tool_id") or "",
                    "phase": "start" if kind == "tool.start" else "done",
                    "ok": not bool(payload.get("is_error")),
                })
            elif kind in ("status.update", "notification.show"):
                text = str(payload.get("text") or "").strip()
                if text:
                    self._sse({"event": "notice", "text": text})
            elif kind == "session.replay_gap":
                self._sse({"event": "gap"})
                return

    # -- send: subscribe FIRST, then submit, so no early delta is missed
    def _handle_send(self):
        body = self._read_json()
        agent = str(body.get("agent") or DEFAULT_AGENT)
        if NO_GATEWAY:
            self._json({"error": "viewer-only panel: it has no gateway to send through"}, 409)
            return
        sid = body.get("session_id")
        text = (body.get("text") or "").strip()
        quote = body.get("quote") or None
        if not sid or not text:
            self._json({"error": "session_id and text required"}, 400)
            return

        bridge = bridge_for(agent)
        if not bridge.ready.wait(timeout=90):
            self._json({"error": "no gateway for agent '%s' after 90s (%s)"
                                 % (agent, bridge.last_error or "no detail")}, 503)
            return
        sub = bridge.subscribe(sid)
        try:
            prompt = build_prompt(text, quote)
            bridge.ensure_session(sid)   # frames only flow for resumed sessions
            receipt = bridge.rpc("prompt.submit", session_id=sid,
                                 input_id=uuid.uuid4().hex, text=prompt)
            admission = (receipt or {}).get("admission_id")
            self._sse_open()
            self._sse({"event": "start", "admission": admission, "sent": prompt})
            self._pump(sub, sid, admission, 900)
        except (BrokenPipeError, ConnectionResetError):
            # Viewer gone: the turn still runs on the owner and lands in the session.
            return
        except Exception as exc:
            try:
                self._sse({"event": "error", "error": f"{type(exc).__name__}: {exc}"})
            except Exception:
                pass
        finally:
            BRIDGE.unsubscribe(sid, sub)


class ChatServer(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        exc = sys.exc_info()[1]
        if isinstance(exc, (ConnectionResetError, BrokenPipeError)):
            return          # a viewer closed its SSE stream — normal, not a crash
        log_crash(*sys.exc_info())


def _announce_gateway() -> None:
    if not BRIDGE.ready.wait(45):
        sys.stderr.write(f"[chat-ui-gw] warning: gateway not attached yet ({BRIDGE.last_error})\n")
        sys.stderr.flush()


def local_ip() -> str:
    """The LAN address a phone on this Wi-Fi can reach.

    Not a UDP probe to 1.1.1.1: with Cloudflare WARP up that route leaves via
    utun4 (172.16.0.2) and the panel advertises a VPN address no phone can
    reach. Ask the wired/wireless interfaces directly and refuse VPN ranges.
    """
    import subprocess

    for iface in ("en0", "en1", "en2", "en3"):
        try:
            out = subprocess.run(["ipconfig", "getifaddr", iface],
                                 capture_output=True, text=True, timeout=2)
        except Exception:                          # noqa: BLE001
            continue
        addr = (out.stdout or "").strip()
        if addr and not addr.startswith(("172.16.", "172.17.", "172.18.",
                                         "172.19.", "172.2", "172.30.",
                                         "172.31.", "100.")):
            return addr
    return "127.0.0.1"


def main() -> None:
    sys.excepthook = log_crash
    threading.excepthook = lambda a: log_crash(a.exc_type, a.exc_value, a.exc_traceback)
    # Bind before the gateway handshake: the port answering immediately beats a
    # launcher timeout when the handshake is slow. Handlers 502 until ready.
    srv = ChatServer((HOST, PORT), Handler)
    threading.Thread(target=idle_reaper, daemon=True, name="idle-reaper").start()
    set_panel_token()
    lan = HOST not in ("127.0.0.1", "localhost", "::1")
    print(f"Serambi (gateway) on http://{HOST}:{PORT} "
          + (f"(exits after {IDLE_EXIT_S}s idle)" if IDLE_EXIT_S > 0 else "(stays up)"), flush=True)
    if lan:
        print(f"  network: http://{local_ip()}:{PORT}/  "
              f"(token in {TOKEN_PATH})", flush=True)
    BRIDGE.start()
    threading.Thread(target=_announce_gateway, daemon=True, name="gw-announce").start()
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    except BaseException as exc:
        log_crash(type(exc), exc, exc.__traceback__)
        raise


if __name__ == "__main__":
    main()
