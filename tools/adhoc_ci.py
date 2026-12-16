"""CI helpers for Ad Hoc distribution.

  register  : pull pending UDIDs from the Parley server, register them in App Store Connect,
              wait until they are ENABLED, tell the server they are registered.
  finalize  : write dist/manifest.plist and dist/built.json (hashes of UDIDs baked into the IPA).

Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH, API_SECRET, BUILD_NUMBER (finalize), BASE.
"""
import hashlib, json, os, plistlib, sys, time, urllib.error, urllib.request
import jwt

BASE = os.environ.get("BASE", "https://im.koifortune.top")
ASC = "https://api.appstoreconnect.apple.com"


def token():
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      open(os.environ["ASC_KEY_PATH"]).read(), algorithm="ES256",
                      headers={"kid": os.environ["ASC_KEY_ID"]})


def asc(path, method="GET", data=None, ok=()):
    req = urllib.request.Request(ASC + path, method=method, data=json.dumps(data).encode() if data else None,
                                 headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        body = e.read().decode()[:400]
        if e.code in ok:
            return {"_error": e.code, "_body": body}
        print("ASC error", e.code, body)
        raise SystemExit(1)


def srv(path, method="GET", data=None):
    req = urllib.request.Request(BASE + path, method=method, data=json.dumps(data).encode() if data else None,
                                 headers={"Authorization": "Bearer " + os.environ["API_SECRET"],
                                          "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read())


def enabled_devices():
    out, url = [], "/v1/devices?limit=200&filter[platform]=IOS&filter[status]=ENABLED"
    while url:
        r = asc(url)
        out += [d["attributes"]["udid"] for d in r["data"]]
        nxt = r.get("links", {}).get("next")
        url = nxt.replace(ASC, "") if nxt else None
    return out


def register():
    pend = srv("/udid/api/pending")
    print("pending:", len(pend))
    done = []
    for p in pend:
        name = ("Parley " + (p.get("device_name") or p.get("product") or "iPhone"))[:40] + " " + p["udid"][-4:]
        r = asc("/v1/devices", "POST", {"data": {"type": "devices", "attributes": {
            "name": name, "platform": "IOS", "udid": p["udid"]}}}, ok=(409, 400))
        if "_error" in r:
            print("device", p["udid"][-6:], "->", r["_error"], r["_body"][:160])
            if r["_error"] == 409:  # already registered
                done.append(p["udid"])
            continue
        done.append(p["udid"])
        print("registered", p["udid"][-6:])
    # wait until ENABLED
    want = {u.upper().replace("-", "") for u in done}
    for _ in range(40):
        have = {u.upper().replace("-", "") for u in enabled_devices()}
        if want <= have:
            break
        time.sleep(15)
    else:
        print("warning: some devices still not ENABLED")
    if done:
        srv("/udid/api/mark", "POST", {"udids": done})
    print("marked:", len(done))


def finalize():
    os.makedirs("dist", exist_ok=True)
    udids = enabled_devices()
    hashes = sorted({hashlib.sha256(u.upper().encode()).hexdigest() for u in udids} |
                    {hashlib.sha256(u.upper().replace("-", "").encode()).hexdigest() for u in udids})
    json.dump({"built_at": int(time.time()), "build": os.environ["BUILD_NUMBER"], "udid_hashes": hashes},
              open("dist/built.json", "w"))
    manifest = {"items": [{
        "assets": [{"kind": "software-package", "url": BASE + "/dl/Parley.ipa"}],
        "metadata": {"bundle-identifier": "com.hkkaifu.parley", "bundle-version": "1.0.0",
                     "kind": "software", "title": "Parley"}}]}
    plistlib.dump(manifest, open("dist/manifest.plist", "wb"))
    print("devices baked:", len(udids))


def revoke_dev():
    """Cloud signing creates a throw-away Apple Development cert on every fresh runner;
    the account only allows a few, so clear them out before building."""
    for c in asc("/v1/certificates?limit=200").get("data", []):
        if c["attributes"]["certificateType"] == "DEVELOPMENT":
            asc("/v1/certificates/" + c["id"], "DELETE", ok=(404,))
            print("revoked dev cert", c["id"])


if __name__ == "__main__":
    {"register": register, "finalize": finalize, "revoke_dev": revoke_dev}[sys.argv[1]]()
