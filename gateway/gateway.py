"""Parley push gateway: Matrix push gateway API (v1) -> APNs (HTTP/2, token auth).

Homeserver (Tuwunel) POSTs /_matrix/push/v1/notify here. Pushers are registered with
format=event_id_only, so we only forward room_id / event_id; the app's Notification
Service Extension fetches and decrypts the real content itself. Nothing sensitive
passes through this process.
"""
import json
import logging
import os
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
_client = httpx.Client(http2=True, timeout=10.0)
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


def send_apns(pushkey: str, env: str, payload: dict, prio_high: bool) -> tuple:
    r = _client.post(
        f"{HOSTS[env]}/3/device/{pushkey}",
        content=json.dumps(payload),
        headers={
            "authorization": f"bearer {provider_token()}",
            "apns-topic": TOPIC,
            "apns-push-type": "alert",
            "apns-priority": "10" if prio_high else "5",
            "apns-expiration": str(int(time.time()) + 3600),
        },
    )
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
    if "unread" in counts:
        payload["aps"]["badge"] = counts["unread"]
    for d in n.get("devices") or []:
        pushkey = d.get("pushkey", "")
        app_id = d.get("app_id", "")
        env = "sandbox" if app_id.endswith(".dev") else "production"
        try:
            status, reason = send_apns(pushkey, env, payload, n.get("prio", "high") != "low")
        except Exception as e:  # network trouble: let the homeserver retry later
            log.warning("apns error for %s…: %s", pushkey[:8], e)
            return jsonify({"error": "apns unreachable"}), 502
        if status == 200:
            log.info("sent %s… (%s)", pushkey[:8], env)
        elif status == 410 or reason in ("BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"):
            log.info("reject %s… %s %s", pushkey[:8], status, reason)
            rejected.append(pushkey)
        else:
            log.warning("apns %s %s for %s…", status, reason, pushkey[:8])
    return jsonify({"rejected": rejected})


if __name__ == "__main__":
    app.run("127.0.0.1", 5100)
