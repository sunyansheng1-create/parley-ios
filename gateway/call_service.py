"""Parley call service: signalling + VoIP push + LiveKit tokens for 1:1 calls.

Runs as a single gunicorn worker (threads); call state is in memory, only VoIP
device tokens are persisted (STATE_PATH). nginx strips /call/ so routes are /v1/...
"""
import collections
import json
import logging
import os
import re
import threading
import time
import uuid
from urllib.parse import quote

import httpx
import jwt
from flask import Flask, jsonify, request

MATRIX = os.environ.get("MATRIX_URL", "https://matrix.koifortune.top")
LIVEKIT_URL = os.environ.get("LIVEKIT_PUBLIC_URL", "wss://im.koifortune.top/livekit/sfu")
LIVEKIT_YAML = os.environ.get("LIVEKIT_YAML", "/opt/livekit/livekit.yaml")
STATE_PATH = os.environ.get("STATE_PATH", "/var/lib/parley-call/state.json")

APNS_KEY_ID = os.environ.get("APNS_KEY_ID", "")
APNS_TEAM_ID = os.environ.get("APNS_TEAM_ID", "")
APNS_KEY_PATH = os.environ.get("APNS_KEY_PATH", "/etc/parley-gateway/AuthKey.p8")
VOIP_TOPIC = os.environ.get("VOIP_TOPIC", "com.hkkaifu.parley.voip")
APNS_HOST = os.environ.get("APNS_HOST", "https://api.push.apple.com")

RING_TIMEOUT = float(os.environ.get("RING_TIMEOUT", "45"))
CALLER_SILENT = float(os.environ.get("CALLER_SILENT", "15"))   # ringing, caller stopped pinging
ACTIVE_SILENT = float(os.environ.get("ACTIVE_SILENT", "30"))   # active, either side silent
WEAK_AGE = float(os.environ.get("WEAK_AGE", "6"))
KEEP_ENDED = float(os.environ.get("KEEP_ENDED", "120"))
INVITES_PER_MIN = int(os.environ.get("INVITES_PER_MIN", "20"))

logging.getLogger("httpx").setLevel(logging.WARNING)  # request URLs contain device tokens
log = logging.getLogger("parley-call")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

app = Flask(__name__)
_http = httpx.Client(timeout=8.0)
_apns = httpx.Client(http2=True, timeout=10.0)
_lock = threading.RLock()

calls = {}        # call_id -> dict
devices = {}      # user_id -> {device_id: voip_token}
_whoami = {}      # token -> (expires, (user_id, device_id))
_profiles = {}    # user_id -> (expires, name)
_invites = collections.defaultdict(collections.deque)


# ---------------------------------------------------------------- secrets
def _load_livekit():
    key = os.environ.get("LIVEKIT_API_KEY")
    secret = os.environ.get("LIVEKIT_API_SECRET")
    if key and secret:
        return key, secret
    in_keys = False
    with open(LIVEKIT_YAML) as f:
        for line in f:
            if re.match(r"^keys\s*:", line):
                in_keys = True
                continue
            if in_keys:
                m = re.match(r"^\s+([^\s:#]+)\s*:\s*(\S+)\s*$", line)
                if m:
                    return m.group(1).strip("'\""), m.group(2).strip("'\"")
                if line.strip() and not line.startswith((" ", "\t")):
                    break
    raise RuntimeError("no livekit key found")


LK_KEY, LK_SECRET = _load_livekit()
try:
    _apns_key = open(APNS_KEY_PATH).read()
except Exception:
    _apns_key = None
    log.warning("APNs key not readable; VoIP push disabled")
_apns_tok = {"jwt": None, "iat": 0}


# ---------------------------------------------------------------- persistence
def _save_devices():
    try:
        os.makedirs(os.path.dirname(STATE_PATH), exist_ok=True)
        tmp = STATE_PATH + ".tmp"
        with open(tmp, "w") as f:
            json.dump(devices, f)
        os.chmod(tmp, 0o600)
        os.replace(tmp, STATE_PATH)
    except Exception as e:
        log.warning("state save failed: %s", e)


def _load_devices():
    try:
        with open(STATE_PATH) as f:
            devices.update(json.load(f))
    except Exception:
        pass


_load_devices()


# ---------------------------------------------------------------- matrix
class Upstream(Exception):
    pass


def authenticate():
    h = request.headers.get("Authorization", "")
    if not h.lower().startswith("bearer "):
        return None
    tok = h[7:].strip()
    if not tok:
        return None
    now = time.time()
    with _lock:
        hit = _whoami.get(tok)
        if hit and hit[0] > now:
            return hit[1]
    try:
        r = _http.get(MATRIX + "/_matrix/client/v3/account/whoami",
                      headers={"Authorization": "Bearer " + tok})
    except Exception as e:
        log.warning("whoami failed: %s", e)
        raise Upstream()
    if r.status_code in (401, 403):
        return None
    if r.status_code != 200:
        raise Upstream()
    j = r.json()
    ident = (j.get("user_id"), j.get("device_id") or "")
    if not ident[0]:
        return None
    with _lock:
        _whoami[tok] = (now + 300, ident)
        if len(_whoami) > 2000:
            for k in [k for k, v in _whoami.items() if v[0] < now]:
                _whoami.pop(k, None)
    return ident


def localpart(uid):
    return uid[1:].split(":", 1)[0]


def display_name(uid):
    now = time.time()
    with _lock:
        hit = _profiles.get(uid)
        if hit and hit[0] > now:
            return hit[1]
    name = None
    try:
        r = _http.get(MATRIX + "/_matrix/client/v3/profile/" + quote(uid, safe=""))
        if r.status_code == 200:
            name = (r.json().get("displayname") or "").strip() or None
    except Exception as e:
        log.warning("profile failed for %s: %s", uid, e)
    name = name or localpart(uid)
    with _lock:
        _profiles[uid] = (now + 600, name)
    return name


# ---------------------------------------------------------------- livekit
def livekit_token(user_id, name, room):
    now = int(time.time())
    claims = {
        "iss": LK_KEY, "sub": user_id, "name": name,
        "nbf": now - 10, "exp": now + 7200,
        "video": {"room": room, "roomJoin": True, "canPublish": True,
                  "canSubscribe": True, "canPublishData": True},
    }
    t = jwt.encode(claims, LK_SECRET, algorithm="HS256")
    return t.decode() if isinstance(t, bytes) else t


# ---------------------------------------------------------------- APNs VoIP
def _provider_token():
    now = int(time.time())
    if _apns_tok["jwt"] is None or now - _apns_tok["iat"] > 40 * 60:
        t = jwt.encode({"iss": APNS_TEAM_ID, "iat": now}, _apns_key, algorithm="ES256",
                       headers={"kid": APNS_KEY_ID})
        _apns_tok["jwt"] = t.decode() if isinstance(t, bytes) else t
        _apns_tok["iat"] = now
    return _apns_tok["jwt"]


def _send_one(user_id, device_id, token, payload):
    try:
        r = _apns.post(
            APNS_HOST + "/3/device/" + token,
            content=json.dumps(payload),
            headers={
                "authorization": "bearer " + _provider_token(),
                "apns-topic": VOIP_TOPIC,
                "apns-push-type": "voip",
                "apns-priority": "10",
                "apns-expiration": "0",
            })
        reason = ""
        if r.status_code != 200:
            try:
                reason = r.json().get("reason", "")
            except Exception:
                reason = r.text[:80]
        log.info("voip %s -> %s… status=%s %s", payload.get("type"), token[:8], r.status_code, reason)
        if r.status_code == 410 or reason in ("BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"):
            with _lock:
                if devices.get(user_id, {}).get(device_id) == token:
                    devices[user_id].pop(device_id, None)
                    if not devices[user_id]:
                        devices.pop(user_id, None)
                    _save_devices()
                    log.info("dropped token %s… (%s)", token[:8], reason)
    except Exception as e:
        log.warning("voip send error %s…: %s", token[:8], e)


def send_voip(user_id, payload):
    """Fire-and-forget push to all VoIP tokens of user. Returns number of targets."""
    if not _apns_key or not APNS_KEY_ID:
        return 0
    with _lock:
        targets = list(devices.get(user_id, {}).items())
    for dev, tok in targets:
        threading.Thread(target=_send_one, args=(user_id, dev, tok, payload), daemon=True).start()
    return len(targets)


# ---------------------------------------------------------------- call logic
def _side(uid, name=None):
    return {"user": uid, "name": name, "last_seen": None, "app_state": "active", "net": "good"}


def _end(c, reason, push_cancel=False):
    """Caller must hold _lock."""
    if c["state"] == "ended":
        return
    c["state"] = "ended"
    c["reason"] = reason
    c["ended"] = time.time()
    log.info("call %s ended: %s", c["id"][:8], reason)
    if push_cancel:
        send_voip(c["callee_id"], {"type": "cancel", "call_id": c["id"]})


def _in_call(uid):
    for c in calls.values():
        if c["state"] != "ended" and uid in (c["caller_id"], c["callee_id"]):
            return True
    return False


def _role(c, uid):
    if uid == c["caller_id"]:
        return "caller"
    if uid == c["callee_id"]:
        return "callee"
    return None


def _peer_status(c, me):
    peer = c["callee" if me == "caller" else "caller"]
    now = time.time()
    if c["state"] == "ended":
        return "gone" if c["reason"] in ("hangup", "lost") else "online"
    if peer["last_seen"] is None:
        return "online"
    age = now - peer["last_seen"]
    if age > WEAK_AGE:
        return "weak"
    if peer["app_state"] == "background":
        return "away"
    return "online"


def _duration(c):
    if not c.get("connected_at"):
        return 0
    end = c.get("ended") or time.time()
    return max(0, int(end - c["connected_at"]))


def sweeper():
    while True:
        time.sleep(1)
        try:
            now = time.time()
            with _lock:
                for cid, c in list(calls.items()):
                    if c["state"] == "ended":
                        if now - c["ended"] > KEEP_ENDED:
                            del calls[cid]
                    elif c["state"] == "ringing":
                        cl = c["caller"]["last_seen"]
                        if now - c["created"] > RING_TIMEOUT:
                            _end(c, "missed", True)
                        elif cl is not None and now - cl > CALLER_SILENT:
                            _end(c, "cancelled", True)
                    elif c["state"] == "active":
                        for side in ("caller", "callee"):
                            ls = c[side]["last_seen"] or c["connected_at"]
                            if now - ls > ACTIVE_SILENT:
                                _end(c, "lost")
                                break
                cutoff = now - 120
                for u in [u for u, d in _invites.items() if not d or d[-1] < cutoff]:
                    del _invites[u]
        except Exception as e:
            log.warning("sweeper error: %s", e)


threading.Thread(target=sweeper, daemon=True).start()


# ---------------------------------------------------------------- http helpers
def err(code, error, **extra):
    d = {"error": error}
    d.update(extra)
    return jsonify(d), code


def guarded(fn):
    def wrapper(*a, **kw):
        try:
            ident = authenticate()
        except Upstream:
            return err(503, "upstream")
        if not ident:
            return err(401, "unauthorized")
        request.ident = ident
        return fn(*a, **kw)
    wrapper.__name__ = fn.__name__
    return wrapper


def body():
    return request.get_json(force=True, silent=True) or {}


# ---------------------------------------------------------------- routes
@app.get("/v1/health")
def health():
    return "ok"


@app.route("/v1/device", methods=["POST", "DELETE"])
@guarded
def device():
    uid, dev = request.ident
    if request.method == "DELETE":
        with _lock:
            if devices.get(uid, {}).pop(dev, None) is not None:
                if not devices[uid]:
                    devices.pop(uid, None)
                _save_devices()
        return jsonify({"ok": True})
    tok = str(body().get("voip_token", "")).strip().lower()
    if not re.match(r"^[0-9a-f]{16,200}$", tok):
        return err(400, "bad_token")
    with _lock:
        devices.setdefault(uid, {})[dev] = tok
        _save_devices()
    log.info("device registered %s/%s %s…", uid, dev, tok[:8])
    return jsonify({"ok": True})


@app.post("/v1/invite")
@guarded
def invite():
    uid, dev = request.ident
    callee = str(body().get("callee", "")).strip()
    if not re.match(r"^@[^:\s@]+:[A-Za-z0-9.\-]+(:\d+)?$", callee):
        return err(400, "bad_callee")
    if callee == uid:
        return err(400, "cannot_call_self")
    now = time.time()
    with _lock:
        q = _invites[uid]
        while q and q[0] < now - 60:
            q.popleft()
        if len(q) >= INVITES_PER_MIN:
            return err(429, "rate_limited")
        q.append(now)
        if _in_call(uid) or _in_call(callee):
            log.info("invite %s -> %s busy", uid, callee)
            return err(409, "busy")
    name = display_name(uid)
    with _lock:
        if _in_call(uid) or _in_call(callee):  # re-check after the slow network call
            return err(409, "busy")
        cid = uuid.uuid4().hex
        c = {"id": cid, "caller_id": uid, "callee_id": callee, "caller_name": name,
             "state": "ringing", "reason": None, "created": time.time(), "connected_at": None,
             "ended": None, "caller": _side(uid, name), "callee": _side(callee)}
        c["caller"]["device"] = dev
        calls[cid] = c
        n = send_voip(callee, {"type": "incoming", "call_id": cid, "caller_id": uid,
                               "caller_name": name})
    log.info("invite %s: %s -> %s push_targets=%d", cid[:8], uid, callee, n)
    return jsonify({"call_id": cid, "livekit_url": LIVEKIT_URL,
                    "token": livekit_token(uid, name, cid),
                    "push": "sent" if n else "none"})


def _get_call(cid):
    c = calls.get(cid)
    if not c:
        return None, err(404, "unknown_call")
    role = _role(c, request.ident[0])
    if not role:
        return None, err(403, "forbidden")
    return (c, role), None


@app.post("/v1/<cid>/accept")
@guarded
def accept(cid):
    uid = request.ident[0]
    with _lock:
        got, e = _get_call(cid)
        if e:
            return e
        c, role = got
        if role != "callee":
            return err(403, "forbidden")
        if c["state"] == "ended":
            return err(409, "ended", reason=c["reason"])
        if c["state"] == "ringing":
            now = time.time()
            c["state"] = "active"
            c["connected_at"] = now
            c["callee"]["last_seen"] = now
            c["callee"]["device"] = request.ident[1]
            log.info("call %s accepted", cid[:8])
    name = display_name(uid)
    return jsonify({"livekit_url": LIVEKIT_URL, "token": livekit_token(uid, name, cid)})


@app.post("/v1/<cid>/decline")
@guarded
def decline(cid):
    with _lock:
        got, e = _get_call(cid)
        if e:
            return e
        c, role = got
        if role != "callee":
            return err(403, "forbidden")
        if c["state"] == "ringing":
            _end(c, "declined")
    return jsonify({"ok": True})


@app.post("/v1/<cid>/end")
@guarded
def end(cid):
    with _lock:
        got, e = _get_call(cid)
        if e:
            return e
        c, role = got
        if c["state"] == "ringing":
            if role == "caller":
                _end(c, "cancelled", True)
            else:
                _end(c, "declined")
        elif c["state"] == "active":
            _end(c, "hangup")
    return jsonify({"ok": True})


@app.post("/v1/<cid>/ping")
@guarded
def ping(cid):
    b = body()
    now = time.time()
    with _lock:
        got, e = _get_call(cid)
        if e:
            return e
        c, role = got
        if c["state"] != "ended":
            me = c[role]
            me["last_seen"] = now
            if b.get("app_state") in ("active", "background"):
                me["app_state"] = b["app_state"]
            if b.get("net") in ("good", "poor"):
                me["net"] = b["net"]
            if c["state"] == "active":
                other = c["callee" if role == "caller" else "caller"]
                if now - (other["last_seen"] or c["connected_at"]) > ACTIVE_SILENT:
                    _end(c, "lost")
        peer = c["callee" if role == "caller" else "caller"]
        return jsonify({"state": c["state"], "reason": c["reason"],
                        "peer": _peer_status(c, role), "peer_net": peer["net"],
                        "duration": _duration(c)})


@app.get("/v1/pending")
@guarded
def pending():
    uid = request.ident[0]
    now = time.time()
    with _lock:
        out = [{"call_id": c["id"], "caller_id": c["caller_id"], "caller_name": c["caller_name"],
                "age": int(now - c["created"])}
               for c in calls.values() if c["state"] == "ringing" and c["callee_id"] == uid]
    return jsonify({"calls": out})


if __name__ == "__main__":
    app.run("127.0.0.1", 5102)
