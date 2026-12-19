"""Parley push gateway: Matrix push gateway API (v1) -> APNs (HTTP/2, token auth).

Homeserver (Tuwunel) POSTs /_matrix/push/v1/notify here. Pushers are registered with
format=event_id_only, so we only forward room_id / event_id; the app's Notification
Service Extension fetches and decrypts the real content itself. Nothing sensitive
passes through this process.
"""
import json
import logging
import os
import re
import threading
import time

import httpx
import jwt
from flask import Flask, jsonify, request

KEY_PATH = os.environ.get("APNS_KEY_PATH", "/etc/parley-gateway/AuthKey.p8")
KEY_ID = os.environ["APNS_KEY_ID"]
TEAM_ID = os.environ["APNS_TEAM_ID"]
TOPIC = os.environ.get("APNS_TOPIC", "com.hkkaifu.parley")
HOSTS = {"production": "https://api.push.apple.com", "sandbox": "https://api.sandbox.push.apple.com"}

log = logging.getLogger("parley-gateway")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = 64 * 1024          # a push notification is tiny; refuse anything bigger
PUSHKEY_RE = re.compile(r"^[0-9A-Fa-f]{32,200}$")
_client = httpx.Client(http2=True, timeout=httpx.Timeout(10.0, connect=5.0),
                       limits=httpx.Limits(max_keepalive_connections=8, keepalive_expiry=300))
_lock = threading.Lock()
_token = {"jwt": None, "iat": 0}
_key = open(KEY_PATH).read()


def provider_token() -> str:
    # APNs wants a fresh token between 20 and 60 minutes old.
    with _lock:
        now = int(time.time())
        if _token["jwt"] is None or now - _token["iat"] > 40 * 60:
            _token["jwt"] = jwt.encode({"iss": TEAM_ID, "iat": now}, _key, algorithm="ES256",
                                       headers={"kid": KEY_ID})
            _token["iat"] = now
        return _token["jwt"]


def send_apns(pushkey: str, env: str, payload: dict, prio_high: bool, collapse_id: str = "") -> tuple:
    headers = {
        "authorization": f"bearer {provider_token()}",
        "apns-topic": TOPIC,
        "apns-push-type": "alert",
        "apns-priority": "10" if prio_high else "5",
        "apns-expiration": str(int(time.time()) + 3600),
    }
    if collapse_id and len(collapse_id.encode()) <= 64:
        headers["apns-collapse-id"] = collapse_id      # a retried notify for the same event replaces, never duplicates
    body = json.dumps(payload)
    for attempt in (1, 2):
        try:
            r = _client.post(f"{HOSTS[env]}/3/device/{pushkey}", content=body, headers=headers)
            break
        except httpx.TransportError:
            if attempt == 2:
                raise
            time.sleep(0.3)          # stale keep-alive connection etc.: one quick retry
    reason = ""
    if r.status_code != 200:
        try:
            reason = r.json().get("reason", "")
        except Exception:
            reason = r.text[:100]
    return r.status_code, reason


@app.get("/_matrix/push/v1/health")
def health():
    return "ok"


@app.post("/_matrix/push/v1/notify")
def notify():
    body = request.get_json(force=True, silent=True) or {}
    n = body.get("notification") or {}
    if not isinstance(n, dict):
        return jsonify({"rejected": []})
    log.info("notify keys=%s room=%s event=%s", sorted(n.keys()), bool(n.get("room_id")), bool(n.get("event_id")))
    rejected = []
    counts = n.get("counts") or {}
    payload = {
        "aps": {
            "alert": {"title": "Parley", "body": "New message"},
            "mutable-content": 1,
            "sound": "chime.wav",
        },
        "room_id": n.get("room_id"),
        "event_id": n.get("event_id"),
    }
    if isinstance(counts, dict) and isinstance(counts.get("unread"), int):
        payload["aps"]["badge"] = counts["unread"]
    devices = [d for d in (n.get("devices") or []) if isinstance(d, dict)][:20]
    failed = 0
    for d in devices:
        pushkey = str(d.get("pushkey", ""))
        app_id = str(d.get("app_id", ""))
        if not PUSHKEY_RE.match(pushkey):
            log.info("reject malformed pushkey")
            rejected.append(pushkey)
            continue
        env = "sandbox" if app_id.endswith(".dev") else "production"
        try:
            status, reason = send_apns(pushkey, env, payload, n.get("prio", "high") != "low",
                                       str(n.get("event_id") or ""))
        except Exception as e:  # network trouble on this device: keep serving the others
            log.warning("apns error for %s…: %s", pushkey[:8], e)
            failed += 1
            continue
        if status == 200:
            log.info("sent %s… (%s)", pushkey[:8], env)
        elif status == 410 or reason in ("BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"):
            log.info("reject %s… %s %s", pushkey[:8], status, reason)
            rejected.append(pushkey)
        else:
            log.warning("apns %s %s for %s…", status, reason, pushkey[:8])
    if devices and failed == len(devices):
        return jsonify({"error": "apns unreachable"}), 502       # nothing got through: let the homeserver retry
    return jsonify({"rejected": rejected})


if __name__ == "__main__":
    app.run("127.0.0.1", 5100)
