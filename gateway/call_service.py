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

SERVER_NAME = os.environ.get("SERVER_NAME", "matrix.koifortune.top")
JWT_URL = os.environ.get("JWT_URL", "http://127.0.0.1:8081")          # lk-jwt-service (Element Call)
LK_API = os.environ.get("LK_API", "http://127.0.0.1:7880")            # LiveKit server API
FOCUS_URL = os.environ.get("FOCUS_URL", "https://chat.koifortune.top/livekit/jwt")
AS_TOKEN = os.environ.get("AS_TOKEN", "")      # appservice -> homeserver
HS_TOKEN = os.environ.get("HS_TOKEN", "")      # homeserver -> appservice
GONE_GRACE = float(os.environ.get("GONE_GRACE", "8"))   # Element side left LiveKit this long => hung up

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
def livekit_token(user_id, name, room, key=None, secret=None):
    now = int(time.time())
    claims = {
        "iss": key or LK_KEY, "sub": user_id, "name": name,
        "nbf": now - 10, "exp": now + 7200,
        "video": {"room": room, "roomJoin": True, "canPublish": True,
                  "canSubscribe": True, "canPublishData": True},
    }
    t = jwt.encode(claims, secret or LK_SECRET, algorithm="HS256")
    return t.decode() if isinstance(t, bytes) else t


# Native Parley<->Parley calls use a second LiveKit (on Aliyun, reachable from mainland China);
# the BWH one is still used for the Element Call bridge.
_lk2 = {"url": "", "key": "", "secret": ""}
try:
    for _ln in open(os.environ.get("LK2_ENV_PATH", "/etc/parley-gateway/lk2.env")):
        if "=" in _ln and not _ln.startswith("#"):
            _k, _v = _ln.strip().split("=", 1)
            _lk2[{"LK2_URL": "url", "LK2_KEY": "key", "LK2_SECRET": "secret"}.get(_k, "_")] = _v
except Exception:
    pass


def native_livekit(user_id, name, room):
    """(url, token) for a native call."""
    if _lk2["url"] and _lk2["key"] and _lk2["secret"]:
        return _lk2["url"], livekit_token(user_id, name, room, _lk2["key"], _lk2["secret"])
    return LIVEKIT_URL, livekit_token(user_id, name, room)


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


# ---------------------------------------------------------------- Huawei HMS Push (Android on Huawei)
_hms_cfg = {"app": os.environ.get("HMS_APP_ID", ""), "id": os.environ.get("HMS_CLIENT_ID", ""),
            "secret": os.environ.get("HMS_CLIENT_SECRET", "")}
if not _hms_cfg["secret"]:
    try:
        for _ln in open(os.environ.get("HMS_ENV_PATH", "/etc/parley-gateway/hms.env")):
            if "=" in _ln and not _ln.startswith("#"):
                _k, _v = _ln.strip().split("=", 1)
                if _k == "HMS_APP_ID":
                    _hms_cfg["app"] = _v
                elif _k == "HMS_CLIENT_ID":
                    _hms_cfg["id"] = _v
                elif _k == "HMS_CLIENT_SECRET":
                    _hms_cfg["secret"] = _v
    except Exception:
        log.warning("HMS config not readable; Huawei push disabled")
HMS_STATE = STATE_PATH + ".hms"
hms = {}            # user_id -> {device_id: hms push token}
_hms_tok = {"t": None, "exp": 0.0}


def _save_hms():
    try:
        tmp = HMS_STATE + ".tmp"
        with open(tmp, "w") as f:
            json.dump(hms, f)
        os.chmod(tmp, 0o600)
        os.replace(tmp, HMS_STATE)
    except Exception as e:
        log.warning("hms state save failed: %s", e)


try:
    with open(HMS_STATE) as _f:
        hms.update(json.load(_f))
except Exception:
    pass


def _hms_access_token():
    with _lock:
        if _hms_tok["t"] and time.time() < _hms_tok["exp"] - 120:
            return _hms_tok["t"]
    r = _http.post("https://oauth-login.cloud.huawei.com/oauth2/v3/token",
                   data={"grant_type": "client_credentials", "client_id": _hms_cfg["id"],
                         "client_secret": _hms_cfg["secret"]})
    j = r.json()
    with _lock:
        _hms_tok["t"] = j["access_token"]
        _hms_tok["exp"] = time.time() + float(j.get("expires_in", 3600))
    return _hms_tok["t"]


def _hms_send_one(user_id, device_id, token, payload, ttl):
    try:
        for attempt in range(2):
            at = _hms_access_token()
            r = _http.post("https://push-api.cloud.huawei.com/v1/%s/messages:send" % _hms_cfg["app"],
                           headers={"Authorization": "Bearer " + at},
                           json={"validate_only": False,
                                 "message": {"data": json.dumps(payload),
                                             "android": {"urgency": "HIGH", "ttl": ttl},
                                             "token": [token]}})
            j = r.json()
            code = str(j.get("code", ""))
            if code == "80200003" and attempt == 0:     # access token expired
                with _lock:
                    _hms_tok["t"] = None
                continue
            log.info("hms %s -> %s… code=%s %s", payload.get("type"), token[:8], code, j.get("msg", "")[:60])
            if code == "80300007":                      # invalid / unregistered token
                with _lock:
                    if hms.get(user_id, {}).get(device_id) == token:
                        hms[user_id].pop(device_id, None)
                        if not hms[user_id]:
                            hms.pop(user_id, None)
                        _save_hms()
            break
    except Exception as e:
        log.warning("hms send error %s…: %s", token[:8], e)


def _hms_notify_call(user_id, device_id, token, payload, ttl):
    """Huawei *notification message* for an incoming call.

    A data message only reaches the app if Huawei lets the process run; with the screen off it often does not. A
    notification message is shown (and played, with the sound of the app's local channel "calls3") by the system
    itself, whether or not the app process exists. The app posts a notification with the same id when it does wake up,
    which then replaces this one (and rings in a loop)."""
    name = payload.get("caller_name") or "Parley"
    notif = {"title": name, "body": "Parley 语音来电", "channel_id": "calls4", "importance": "HIGH",
             "visibility": "PUBLIC", "notify_id": 2001, "auto_clear": 45000, "foreground_show": False,
             "click_action": {"type": 3}}
    try:
        for with_category in (True, False):
            android = {"urgency": "HIGH", "ttl": ttl, "notification": notif}
            if with_category:
                android["category"] = "VOIP"      # only honoured once Huawei granted the self-classification right
            for attempt in range(2):
                at = _hms_access_token()
                r = _http.post("https://push-api.cloud.huawei.com/v1/%s/messages:send" % _hms_cfg["app"],
                               headers={"Authorization": "Bearer " + at},
                               json={"validate_only": False,
                                     "message": {"android": android, "token": [token]}})
                j = r.json()
                code = str(j.get("code", ""))
                if code == "80200003" and attempt == 0:
                    with _lock:
                        _hms_tok["t"] = None
                    continue
                break
            log.info("hms notify incoming -> %s… category=%s code=%s %s", token[:8], with_category, code,
                     j.get("msg", "")[:80])
            if code == "80000000" or code == "80300007":
                break
    except Exception as e:
        log.warning("hms notify error %s…: %s", token[:8], e)


def send_hms(user_id, payload, ttl="60s"):
    if not _hms_cfg["secret"]:
        return 0
    with _lock:
        targets = list(hms.get(user_id, {}).items())
    for dev, tok in targets:
        threading.Thread(target=_hms_send_one, args=(user_id, dev, tok, payload, ttl), daemon=True).start()
        if payload.get("type") == "incoming":
            threading.Thread(target=_hms_notify_call, args=(user_id, dev, tok, payload, ttl), daemon=True).start()
    return len(targets)


def send_voip(user_id, payload):
    """Fire-and-forget push to all VoIP tokens of user. Returns number of targets."""
    n_hms = send_hms(user_id, payload, "60s" if payload.get("type") == "incoming" else "30s")
    if not _apns_key or not APNS_KEY_ID:
        return n_hms
    with _lock:
        targets, seen = [], set()
        for dev, tok in devices.get(user_id, {}).items():
            if tok.startswith("android:"):
                continue                      # no push for Android: it polls /pending
            if tok not in seen:
                seen.add(tok)
                targets.append((dev, tok))
    for dev, tok in targets:
        threading.Thread(target=_send_one, args=(user_id, dev, tok, payload), daemon=True).start()
    return len(targets) + n_hms


# ---------------------------------------------------------------- Element Call (MatrixRTC) bridge
# Parley <-> Element interop. Element X / Element Web place calls with Element Call:
# a call.member state event + an rtc.notification "ring" event in the room, media on
# LiveKit with a token from lk-jwt-service. We speak exactly that on behalf of Parley
# users (appservice masquerading), so unmodified Element clients can ring and answer.
MEMBER_TYPE = "org.matrix.msc3401.call.member"
RING_TYPES = {"org.matrix.msc4075.rtc.notification", "m.rtc.notification",
              "org.matrix.msc4075.call.notify", "m.call.notify"}
DECLINE_TYPES = {"org.matrix.msc4310.rtc.decline", "m.rtc.decline"}
SEND_RING_TYPE = "org.matrix.msc4075.rtc.notification"
SEND_DECLINE_TYPE = "org.matrix.msc4310.rtc.decline"


def q(x):
    return quote(x, safe="")


_tokens = {}   # user_id -> latest Matrix access token seen on an authenticated call (memory only)


def mx(method, path, user, js=None, timeout=8):
    """Matrix client-API request as `user`, with that user's own token (no appservice needed)."""
    tok = _tokens.get(user)
    if not tok:
        raise RuntimeError("no token for " + user)
    return _http.request(method, MATRIX + "/_matrix/client/v3" + path, json=js,
                         headers={"Authorization": "Bearer " + tok}, timeout=timeout)


def joined_members(room_id, as_user):
    r = mx("GET", "/rooms/%s/joined_members" % q(room_id), as_user)
    if r.status_code != 200:
        return None
    return list((r.json().get("joined") or {}).keys())


def room_encrypted(room_id, as_user):
    r = mx("GET", "/rooms/%s/state/m.room.encryption/" % q(room_id), as_user)
    return r.status_code == 200


def find_dm(user, peer):
    """Unencrypted two-person room shared by user and peer (or the encrypted one if only that)."""
    r = mx("GET", "/user/%s/account_data/m.direct" % q(user), user)
    rooms = (r.json().get(peer) or []) if r.status_code == 200 else []
    enc = None
    for rid in rooms:
        m = joined_members(rid, user)
        if m is None or peer not in m or len(m) != 2:
            continue
        if room_encrypted(rid, user):
            enc = enc or rid
            continue
        return rid, False
    return (enc, True) if enc else (None, False)


def lk_join_token(user, room_id, device):
    """LiveKit token for the Element Call room of `room_id`, minted by lk-jwt-service."""
    r = mx("POST", "/user/%s/openid/request_token" % q(user), user, {})
    r.raise_for_status()
    r = _http.post(JWT_URL + "/sfu/get", json={"room": room_id, "openid_token": r.json(),
                                               "device_id": device}, timeout=10)
    r.raise_for_status()
    t = r.json()["jwt"]
    alias = jwt.decode(t, options={"verify_signature": False})["video"]["room"]
    return t, alias


def lk_participants(alias):
    now = int(time.time())
    tok = jwt.encode({"iss": LK_KEY, "nbf": now - 10, "exp": now + 60,
                      "video": {"roomAdmin": True, "room": alias}}, LK_SECRET, algorithm="HS256")
    tok = tok.decode() if isinstance(tok, bytes) else tok
    r = _http.post(LK_API + "/twirp/livekit.RoomService/ListParticipants", json={"room": alias},
                   headers={"Authorization": "Bearer " + tok}, timeout=3)
    if r.status_code == 404:
        return []
    if r.status_code != 200:
        return None
    return [p.get("identity", "") for p in r.json().get("participants", [])]


def member_join(user, device, room_id):
    content = {"application": "m.call", "call_id": "", "device_id": device, "expires": 14400000,
               "foci_preferred": [{"livekit_alias": room_id, "livekit_service_url": FOCUS_URL,
                                   "type": "livekit"}],
               "focus_active": {"focus_selection": "multi_sfu", "type": "livekit"},
               "m.call.intent": "audio", "membershipID": "%s:%s" % (user, device), "scope": "m.room"}
    key = "_%s_%s_m.call" % (user, device)
    r = mx("PUT", "/rooms/%s/state/%s/%s" % (q(room_id), q(MEMBER_TYPE), q(key)), user, content)
    if r.status_code != 200:
        log.warning("member_join %s failed: %s %s", user, r.status_code, r.text[:120])
        return None
    return r.json().get("event_id")


def member_leave(user, device, room_id):
    key = "_%s_%s_m.call" % (user, device)
    r = mx("PUT", "/rooms/%s/state/%s/%s" % (q(room_id), q(MEMBER_TYPE), q(key)), user, {})
    if r.status_code != 200:
        log.warning("member_leave %s failed: %s", user, r.status_code)


def send_event(room_id, user, etype, content):
    r = mx("PUT", "/rooms/%s/send/%s/%s" % (q(room_id), q(etype), uuid.uuid4().hex), user, content)
    if r.status_code != 200:
        log.warning("send %s failed: %s %s", etype, r.status_code, r.text[:120])
        return None
    return r.json().get("event_id")


def send_ring(room_id, sender, callee, member_eid):
    content = {"m.mentions": {"user_ids": [callee], "room": False}, "notification_type": "ring",
               "sender_ts": int(time.time() * 1000), "lifetime": int(RING_TIMEOUT * 1000),
               "m.call.intent": "audio"}
    if member_eid:
        content["m.relates_to"] = {"rel_type": "m.reference", "event_id": member_eid}
    return send_event(room_id, sender, SEND_RING_TYPE, content)


def _bridge_cleanup(room_id, joined):
    for user, dev in joined:
        try:
            member_leave(user, dev, room_id)
        except Exception as e:
            log.warning("bridge cleanup failed: %s", e)


def _bridge_join_async(c, user, dev):
    """Publish the Parley user's call membership so Element shows them as a participant."""
    def run():
        try:
            if member_join(user, dev, c["room_id"]):
                with _lock:
                    if (user, dev) not in c["joined"]:
                        c["joined"].append((user, dev))
                    ended = c["state"] == "ended"
                if ended:  # call ended while we were joining
                    _bridge_cleanup(c["room_id"], [(user, dev)])
                    with _lock:
                        c["joined"] = [j for j in c["joined"] if j != (user, dev)]
        except Exception as e:
            log.warning("bridge join failed: %s", e)
    threading.Thread(target=run, daemon=True).start()


def bridge_watcher():
    """Element has no ping API: derive its presence from who is in the LiveKit room."""
    while True:
        time.sleep(1.5)
        try:
            with _lock:
                snap = [(c["id"], c["alias"], c["element_user"]) for c in calls.values()
                        if c.get("bridge") and c["state"] != "ended" and c.get("alias")]
            for cid, alias, eu in snap:
                parts = lk_participants(alias)
                if parts is None:
                    continue
                present = any(p.startswith(eu + ":") for p in parts)
                with _lock:
                    c = calls.get(cid)
                    if not c or c["state"] == "ended":
                        continue
                    now = time.time()
                    side = c[c["element_side"]]
                    if present:
                        side["last_seen"] = now
                        side["seen"] = True
                        side["absent_since"] = None
                        if c["state"] == "ringing" and c["element_side"] == "callee":
                            c["state"] = "active"        # Element answered our call
                            c["connected_at"] = now
                            log.info("call %s answered on Element side", cid[:8])
                    else:
                        if side.get("seen"):
                            side["absent_since"] = side.get("absent_since") or now
                            if now - side["absent_since"] > GONE_GRACE:
                                _end(c, "hangup" if c["state"] == "active" else "cancelled", True)
                        elif c["element_side"] == "caller" and now - c["created"] > 30:
                            _end(c, "cancelled", True)
        except Exception as e:
            log.warning("bridge watcher error: %s", e)


threading.Thread(target=bridge_watcher, daemon=True).start()


# ---- appservice transactions (events from the homeserver)
_seen_txn = collections.deque(maxlen=300)


def _find_bridge_calls(room_id, user=None, ring_event=None):
    out = []
    for c in calls.values():
        if c.get("bridge") and c["state"] != "ended" and c["room_id"] == room_id:
            if user is not None and c["element_user"] != user:
                continue
            if ring_event is not None and c.get("ring_event") != ring_event:
                continue
            out.append(c)
    return out


def _handle_ring(ev):
    room, sender, content = ev["room_id"], ev["sender"], ev.get("content") or {}
    if not sender.endswith(":" + SERVER_NAME):
        return
    if time.time() - ev.get("origin_server_ts", 0) / 1000.0 > 40:
        return  # stale (e.g. replayed after downtime)
    members = joined_members(room, sender)
    if not members or len(members) != 2 or sender not in members:
        log.info("ring in %s ignored: not a 1:1 room", room[:12])
        return
    callee = [m for m in members if m != sender][0]
    with _lock:
        has_dev = bool(devices.get(callee))
        dup = any(c.get("ring_event") == ev["event_id"] for c in calls.values())
        busy = _in_call(callee) or _in_call(sender)
    if dup or not has_dev:
        return  # callee is not a Parley user: Element handles the ring itself
    if busy:
        log.info("ring %s -> %s ignored: busy", sender, callee)
        return
    try:
        _, alias = lk_join_token(callee, room, "PARLEYPRE")
    except Exception as e:
        log.warning("ring: lk token failed: %s", e)
        return
    name = display_name(sender)
    with _lock:
        if _in_call(callee):
            return
        cid = uuid.uuid4().hex
        c = {"id": cid, "caller_id": sender, "callee_id": callee, "caller_name": name,
             "state": "ringing", "reason": None, "created": time.time(), "connected_at": None,
             "ended": None, "caller": _side(sender, name), "callee": _side(callee),
             "bridge": "element", "element_side": "caller", "element_user": sender,
             "room_id": room, "alias": alias, "ring_event": ev["event_id"], "joined": []}
        c["caller"]["last_seen"] = time.time()
        calls[cid] = c
        n = send_voip(callee, {"type": "incoming", "call_id": cid, "caller_id": sender,
                               "caller_name": name})
    log.info("element ring %s: %s -> %s push_targets=%d", cid[:8], sender, callee, n)


def _on_event(ev):
    t = ev.get("type", "")
    sender = ev.get("sender", "")
    room = ev.get("room_id", "")
    content = ev.get("content") or {}
    if "call" in t or "rtc" in t:
        # call signalling only (never message bodies): useful to learn client behaviour
        log.info("AS event %s from %s state_key=%s content=%s", t, sender, ev.get("state_key"),
                 json.dumps(content)[:400])
    if t in RING_TYPES:
        if (content.get("notification_type") or content.get("notify_type")) == "ring":
            threading.Thread(target=_safe, args=(_handle_ring, ev), daemon=True).start()
    elif t in DECLINE_TYPES:
        target = (content.get("m.relates_to") or {}).get("event_id")
        with _lock:
            for c in _find_bridge_calls(room, ring_event=target):
                if c["state"] == "ringing" and c["element_side"] == "callee":
                    _end(c, "declined")
    elif t == MEMBER_TYPE and not content and sender:
        with _lock:   # Element user left the call
            for c in _find_bridge_calls(room, user=sender):
                if c["element_side"] == "caller" and c["state"] == "ringing":
                    _end(c, "cancelled", True)
                elif c["state"] == "active":
                    _end(c, "hangup")


def _safe(fn, *a):
    try:
        fn(*a)
    except Exception as e:
        log.warning("%s failed: %s", fn.__name__, e)


# ---------------------------------------------------------------- call records in the chat
def _post_record(c):
    """Leave a one-line call record in the DM, sent as the caller (so it shows on the caller's side)."""
    reason = c["reason"]
    dur = 0
    if c.get("connected_at"):
        dur = max(0, int((c.get("ended") or time.time()) - c["connected_at"]))
    if dur > 0 or (c.get("connected_at") and reason in ("hangup", "lost")):
        text = "📞 语音通话 · 通话时长 %02d:%02d" % (dur // 60, dur % 60)
        if reason == "lost":
            text += "（网络中断）"
    else:
        text = {"declined": "已拒绝", "cancelled": "已取消", "missed": "未接听", "busy": "对方忙线",
                "lost": "未接通"}.get(reason, "未接通")
        text = "📞 语音通话 · " + text
    uid = c["caller_id"]
    room = c.get("room_hint") or c.get("room_id")
    if not room:
        room, enc = find_dm(uid, c["callee_id"])
        if enc:
            return
    elif room_encrypted(room, uid):
        return
    if not room:
        return
    send_event(room, uid, "m.room.message", {"msgtype": "m.notice", "body": text,
                                            "app.parley.call": {"reason": reason, "duration": dur}})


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
        # A live callee app notices the end through its 2 s ping; only wake a suspended one.
        ls = c["callee"]["last_seen"]
        if ls is None or time.time() - ls > 5:
            send_voip(c["callee_id"], {"type": "cancel", "call_id": c["id"]})
    if not (c.get("bridge") and c.get("element_side") == "caller"):
        threading.Thread(target=_safe, args=(_post_record, dict(c)), daemon=True).start()
    if c.get("bridge") and c.get("joined"):
        joined, c["joined"] = list(c["joined"]), []
        threading.Thread(target=_bridge_cleanup, args=(c["room_id"], joined), daemon=True).start()
    if c.get("bridge") and c.get("element_side") == "caller" and reason == "declined":
        threading.Thread(target=_safe, args=(
            send_event, c["room_id"], c["callee_id"], SEND_DECLINE_TYPE,
            {"m.relates_to": {"rel_type": "m.reference", "event_id": c.get("ring_event")}}),
            daemon=True).start()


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


_reqlog = collections.defaultdict(collections.deque)   # user -> recent request timestamps
RATE_PER_MIN = int(os.environ.get("RATE_PER_MIN", "240"))


def _hit(table, key, limit, window=60.0):
    """Sliding-window counter. True when `key` is over `limit` events in the last `window` seconds."""
    now = time.time()
    with _lock:
        q = table[key]
        while q and q[0] < now - window:
            q.popleft()
        if len(q) >= limit:
            return True
        q.append(now)
        if len(table) > 5000:                       # bound memory against key-spraying
            for k in [k for k, d in table.items() if not d or d[-1] < now - window]:
                table.pop(k, None)
    return False


def guarded(fn):
    def wrapper(*a, **kw):
        try:
            ident = authenticate()
        except Upstream:
            return err(503, "upstream")
        if not ident:
            return err(401, "unauthorized")
        if _hit(_reqlog, ident[0], RATE_PER_MIN):
            return err(429, "rate_limited")
        request.ident = ident
        _tokens[ident[0]] = request.headers.get("Authorization", "")[7:].strip()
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
        _tokens.pop(uid, None)          # signed out: forget the stored access token too
        with _lock:
            if devices.get(uid, {}).pop(dev, None) is not None:
                if not devices[uid]:
                    devices.pop(uid, None)
                _save_devices()
            if hms.get(uid, {}).pop(dev, None) is not None:
                if not hms[uid]:
                    hms.pop(uid, None)
                _save_hms()
        return jsonify({"ok": True})
    b0 = body()
    ht = str(b0.get("hms_token", "")).strip()
    if ht and re.match(r"^[A-Za-z0-9_\-:.=]{20,400}$", ht):
        with _lock:
            for u in list(hms):
                for d in list(hms[u]):
                    if hms[u][d] == ht and (u, d) != (uid, dev):
                        del hms[u][d]
                if not hms[u]:
                    del hms[u]
            hms.setdefault(uid, {})[dev] = ht
            _save_hms()
        log.info("hms token registered %s/%s %s…", uid, dev, ht[:8])
        if not b0.get("voip_token"):
            return jsonify({"ok": True})
    tok = str(b0.get("voip_token", "")).strip().lower()
    if not re.match(r"^[0-9a-f]{16,200}$", tok):
        return err(400, "bad_token")
    if b0.get("android"):
        # Android has no APNs token: it polls /pending while its foreground service runs.
        tok = "android:" + tok
    with _lock:
        # One phone = one VoIP token. Re-installs / account switches leave stale (user, device)
        # entries with the same token, which made every call ring the phone several times.
        for u in list(devices):
            for d in list(devices[u]):
                if devices[u][d] == tok and (u, d) != (uid, dev):
                    del devices[u][d]
            if not devices[u]:
                del devices[u]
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
    hint = str(body().get("room_id", "")).strip()
    with _lock:
        native = bool(devices.get(callee))
    if not native:
        return _invite_element(uid, dev, callee, name, hint)
    with _lock:
        if _in_call(uid) or _in_call(callee):  # re-check after the slow network call
            return err(409, "busy")
        cid = uuid.uuid4().hex
        c = {"id": cid, "caller_id": uid, "callee_id": callee, "caller_name": name,
             "state": "ringing", "reason": None, "created": time.time(), "connected_at": None,
             "ended": None, "caller": _side(uid, name), "callee": _side(callee)}
        c["caller"]["device"] = dev
        c["room_hint"] = hint
        calls[cid] = c
        n = send_voip(callee, {"type": "incoming", "call_id": cid, "caller_id": uid,
                               "caller_name": name})
    log.info("invite %s: %s -> %s push_targets=%d", cid[:8], uid, callee, n)
    lk_url, lk_tok = native_livekit(uid, name, cid)
    return jsonify({"call_id": cid, "livekit_url": lk_url,
                    "token": lk_tok,
                    "push": "sent" if n else "none"})


def _invite_element(uid, dev, callee, name, room_id):  # noqa
    """Callee has no Parley VoIP device: ring them through Element Call (MatrixRTC)."""
    try:
        if room_id:
            m = joined_members(room_id, uid)
            if m is None or callee not in m or len(m) != 2:
                room_id = ""
        if room_id:
            enc = room_encrypted(room_id, uid)
        else:
            room_id, enc = find_dm(uid, callee)
        if not room_id:
            return err(422, "no_room")
        if enc:
            return err(422, "encrypted")
        token, alias = lk_join_token(uid, room_id, dev or "PARLEY")
        member_eid = member_join(uid, dev or "PARLEY", room_id)
        ring_eid = send_ring(room_id, uid, callee, member_eid)
    except Exception as e:
        log.warning("element invite failed: %s", e)
        return err(502, "bridge_failed")
    with _lock:
        if _in_call(uid) or _in_call(callee):
            threading.Thread(target=_bridge_cleanup, args=(room_id, [(uid, dev or "PARLEY")]),
                             daemon=True).start()
            return err(409, "busy")
        cid = uuid.uuid4().hex
        c = {"id": cid, "caller_id": uid, "callee_id": callee, "caller_name": name,
             "state": "ringing", "reason": None, "created": time.time(), "connected_at": None,
             "ended": None, "caller": _side(uid, name), "callee": _side(callee),
             "bridge": "element", "element_side": "callee", "element_user": callee,
             "room_id": room_id, "alias": alias, "ring_event": ring_eid,
             "joined": [(uid, dev or "PARLEY")]}
        c["caller"]["device"] = dev
        calls[cid] = c
    log.info("element invite %s: %s -> %s room=%s", cid[:8], uid, callee, room_id[:12])
    return jsonify({"call_id": cid, "livekit_url": LIVEKIT_URL, "token": token, "push": "element"})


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
    bridge_tok = None
    with _lock:
        got, e = _get_call(cid)
        if e:
            return e
        c, role = got
        if role != "callee":
            return err(403, "forbidden")
        if c["state"] == "ended":
            return err(409, "ended", reason=c["reason"])
        is_bridge = c.get("bridge") == "element"
        room_id = c.get("room_id")
    if is_bridge:  # token must come from lk-jwt-service so Element joins the same room
        try:
            bridge_tok, _ = lk_join_token(uid, room_id, request.ident[1] or "PARLEY")
        except Exception as ex:
            log.warning("bridge accept token failed: %s", ex)
            return err(502, "bridge_failed")
    with _lock:
        if c["state"] == "ended":
            return err(409, "ended", reason=c["reason"])
        if c["state"] == "ringing":
            now = time.time()
            c["state"] = "active"
            c["connected_at"] = now
            c["callee"]["last_seen"] = now
            c["callee"]["device"] = request.ident[1]
            log.info("call %s accepted", cid[:8])
    if is_bridge:
        _bridge_join_async(c, uid, request.ident[1] or "PARLEY")
        return jsonify({"livekit_url": LIVEKIT_URL, "token": bridge_tok})
    name = display_name(uid)
    lk_url, lk_tok = native_livekit(uid, name, cid)
    return jsonify({"livekit_url": lk_url, "token": lk_tok})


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


# ---- appservice API (called by the homeserver; see tuwunel.toml [global.appservice.parleybridge])
def _as_authorized():
    h = request.headers.get("Authorization", "")
    tok = h[7:].strip() if h.lower().startswith("bearer ") else request.args.get("access_token", "")
    return bool(HS_TOKEN) and tok == HS_TOKEN


@app.route("/as/transactions/<txn>", methods=["PUT"])
@app.route("/as/_matrix/app/v1/transactions/<txn>", methods=["PUT"])
def as_transaction(txn):
    if not _as_authorized():
        return err(403, "M_FORBIDDEN")
    if txn in _seen_txn:
        return jsonify({})
    _seen_txn.append(txn)
    for ev in (body().get("events") or []):
        try:
            _on_event(ev)
        except Exception as e:
            log.warning("AS event error: %s", e)
    return jsonify({})


@app.route("/as/users/<path:_u>", methods=["GET"])
@app.route("/as/rooms/<path:_r>", methods=["GET"])
@app.route("/as/_matrix/app/v1/users/<path:_u>", methods=["GET"])
@app.route("/as/_matrix/app/v1/rooms/<path:_r>", methods=["GET"])
def as_query(**_):
    return err(404, "M_NOT_FOUND") if _as_authorized() else err(403, "M_FORBIDDEN")


@app.route("/as/ping", methods=["POST"])
@app.route("/as/_matrix/app/v1/ping", methods=["POST"])
def as_ping():
    return jsonify({}) if _as_authorized() else err(403, "M_FORBIDDEN")


if __name__ == "__main__":
    app.run("127.0.0.1", 5102)

