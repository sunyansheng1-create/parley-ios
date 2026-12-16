"""Minimal App Store Connect API helper. Key stays in C:\\Users\\min\\parley-secrets (never printed)."""
import json, sys, time, urllib.request, urllib.error
import jwt  # pip install pyjwt cryptography

KEY_ID = "VJX7HKP75R"
ISSUER = "3f205df8-53ec-4fe7-b25d-23601d86a252"
KEY_FILE = r"C:\Users\min\parley-secrets\AuthKey_VJX7HKP75R.p8"


def token():
    now = int(time.time())
    return jwt.encode({"iss": ISSUER, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      open(KEY_FILE).read(), algorithm="ES256", headers={"kid": KEY_ID})


def api(path, method="GET", data=None):
    req = urllib.request.Request("https://api.appstoreconnect.apple.com" + path, method=method,
                                 data=json.dumps(data).encode() if data is not None else None,
                                 headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            b = r.read()
    except urllib.error.HTTPError as e:
        print("HTTP", e.code, e.read().decode()[:800])
        raise SystemExit(1)
    return json.loads(b) if b else {}


if __name__ == "__main__":
    print(json.dumps(api(sys.argv[1], *(sys.argv[2:3] or [])), ensure_ascii=False, indent=1)[:4000])
