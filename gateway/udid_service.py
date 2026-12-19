"""Parley UDID self-service (Ad Hoc distribution).

Flow
  1. User opens /udid/ in Safari, types the team passcode, taps the button.
  2. /udid/enroll returns an (optionally signed) "Profile Service" .mobileconfig.
  3. iOS installs it and POSTs the device attributes (CMS-signed plist) to /udid/callback.
  4. We store the UDID in a queue and answer 301 -> /udid/done, which shows the UDID.
  5. CI (GitHub Actions) pulls the queue via /udid/api/pending, registers the devices in
     App Store Connect, builds an Ad Hoc IPA and uploads it to /var/www/im/dl/.

No Apple credentials live on this server.
"""
import hashlib
import hmac
import json
import os
import plistlib
import re
import subprocess
import tempfile
import threading
import time
import uuid

from flask import Flask, Response, jsonify, redirect, request

BASE = os.environ.get("PUBLIC_BASE", "https://im.koifortune.top")
STATE = os.environ.get("STATE_FILE", "/var/lib/parley-udid/devices.json")
BUILT = os.environ.get("BUILT_FILE", "/var/www/im/dl/built.json")
SECRET = os.environ["TOKEN_SECRET"].encode()          # signs enroll tokens
ENROLL_CODE = os.environ["ENROLL_CODE"]               # team passcode typed by users
API_SECRET = os.environ["API_SECRET"]                 # used by CI
SIGN_CERT = os.environ.get("SIGN_CERT", "/etc/letsencrypt/live/im.koifortune.top/fullchain.pem")
SIGN_KEY = os.environ.get("SIGN_KEY", "/etc/letsencrypt/live/im.koifortune.top/privkey.pem")
UDID_RE = re.compile(r"^[0-9A-Fa-f]{8}-?[0-9A-Fa-f]{16}$|^[0-9A-Fa-f]{40}$")

app = Flask(__name__)
_lock = threading.Lock()
_attempts = {}


def load():
    try:
        return json.load(open(STATE))
    except Exception:
        return {}


def save(d):
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    tmp = STATE + ".tmp"
    json.dump(d, open(tmp, "w"), ensure_ascii=False, indent=1)
    os.replace(tmp, STATE)


def make_token():
    ts = str(int(time.time()))
    sig = hmac.new(SECRET, ts.encode(), hashlib.sha256).hexdigest()[:24]
    return f"{ts}.{sig}"


def check_token(t):
    try:
        ts, sig = t.split(".")
        good = hmac.new(SECRET, ts.encode(), hashlib.sha256).hexdigest()[:24]
        return hmac.compare_digest(sig, good) and time.time() - int(ts) < 1800
    except Exception:
        return False


def sha(udid):
    return hashlib.sha256(udid.upper().encode()).hexdigest()


def built_hashes():
    try:
        return set(json.load(open(BUILT)).get("udid_hashes", []))
    except Exception:
        return set()


def sign(data: bytes) -> bytes:
    try:
        with tempfile.NamedTemporaryFile(delete=False) as f:
            f.write(data)
            src = f.name
        out = subprocess.run(
            ["openssl", "smime", "-sign", "-signer", SIGN_CERT, "-inkey", SIGN_KEY, "-nodetach",
             "-outform", "der", "-in", src], capture_output=True, timeout=10)
        os.unlink(src)
        return out.stdout if out.returncode == 0 and out.stdout else data
    except Exception:
        return data


@app.get("/udid/enroll")
def enroll():
    ip = request.headers.get("X-Forwarded-For", request.remote_addr)
    n = _attempts.get(ip, (0, 0))
    if time.time() - n[1] > 600:
        n = (0, time.time())
    if n[0] >= 10:
        return "尝试次数过多，请 10 分钟后再试", 429
    if not hmac.compare_digest(request.args.get("code", ""), ENROLL_CODE):
        _attempts[ip] = (n[0] + 1, n[1])
        return redirect("/udid/?err=1", 302)
    payload = {
        "PayloadType": "Profile Service",
        "PayloadVersion": 1,
        "PayloadIdentifier": "com.hkkaifu.parley.enroll",
        "PayloadUUID": str(uuid.uuid4()).upper(),
        "PayloadDisplayName": "Parley 设备登记",
        "PayloadOrganization": "KAIFU HOLDING LIMITED",
        "PayloadDescription": "仅用于读取本设备的 UDID，以便安装 Parley 测试版。不会安装证书或修改任何设置。",
        "PayloadContent": {
            "URL": f"{BASE}/udid/callback?t={make_token()}",
            "DeviceAttributes": ["UDID", "PRODUCT", "VERSION", "DEVICE_NAME"],
        },
    }
    body = sign(plistlib.dumps(payload))
    return Response(body, mimetype="application/x-apple-aspen-config",
                    headers={"Content-Disposition": 'attachment; filename="parley-enroll.mobileconfig"'})


@app.post("/udid/callback")
def callback():
    if not check_token(request.args.get("t", "")):
        return "expired", 403
    raw = request.get_data()
    m = re.search(rb"<\?xml.*?</plist>", raw, re.S)
    if not m:
        return "bad payload", 400
    try:
        info = plistlib.loads(m.group(0))
    except Exception:
        return "bad plist", 400
    udid = str(info.get("UDID", "")).strip()
    if not UDID_RE.match(udid):
        return "bad udid", 400
    with _lock:
        d = load()
        if udid.upper() not in d:
            d[udid.upper()] = {
                "udid": udid,
                "product": info.get("PRODUCT", ""),
                "version": info.get("VERSION", ""),
                "device_name": info.get("DEVICE_NAME", ""),
                "added": int(time.time()),
                "registered": False,
            }
            save(d)
    # Apple requires a 301 so the device opens the result page in Safari.
    return redirect(f"{BASE}/udid/done.html?u={udid}", 301)


@app.get("/udid/status")
def status():
    u = request.args.get("u", "").upper()
    if not UDID_RE.match(u):
        return jsonify(state="unknown")
    d = load().get(u)
    if not d:
        return jsonify(state="unknown")
    # The timestamps let the page draw a progress bar that survives reloads.
    extra = dict(added=d.get("added"), registered_at=d.get("registered_at"), now=int(time.time()))
    resp = None
    if sha(u) in built_hashes():
        resp = jsonify(state="ready", **extra)
    else:
        resp = jsonify(state="registered" if d.get("registered") else "pending", **extra)
    resp.headers["Cache-Control"] = "no-store"
    return resp


def _auth():
    return hmac.compare_digest(request.headers.get("Authorization", ""), f"Bearer {API_SECRET}")


@app.get("/udid/api/pending")
def pending():
    if not _auth():
        return "forbidden", 403
    d = load()
    return jsonify([v for v in d.values() if not v.get("registered")])


@app.post("/udid/api/mark")
def mark():
    if not _auth():
        return "forbidden", 403
    udids = (request.get_json(silent=True) or {}).get("udids", [])
    with _lock:
        d = load()
        for u in udids:
            if u.upper() in d:
                d[u.upper()]["registered"] = True
                d[u.upper()].setdefault("registered_at", int(time.time()))
        save(d)
    return jsonify(ok=True)


if __name__ == "__main__":
    app.run("127.0.0.1", 5101)
