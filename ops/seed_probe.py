import json, urllib.request, urllib.parse
HS = "https://matrix.koifortune.top"
pw = [l.split(": ",1)[1].strip() for l in open(r"C:\Users\min\parley-secrets\demo-accounts.txt") if l.startswith("password")][0]
def call(path, method="GET", data=None, tok=None):
    req = urllib.request.Request(HS + path, method=method, data=json.dumps(data).encode() if data is not None else None,
        headers={"Content-Type": "application/json", **({"Authorization": "Bearer " + tok} if tok else {})})
    try:
        with urllib.request.urlopen(req, timeout=60) as r: return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e: return {"_err": e.code, "body": e.read().decode()[:300]}
for u in ("parley_review", "parley_demo"):
    r = call("/_matrix/client/v3/login", "POST", {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": u}, "password": pw, "initial_device_display_name": "seed"})
    if "access_token" not in r: print(u, r); continue
    tok = r["access_token"]; uid = r["user_id"]
    j = call("/_matrix/client/v3/joined_rooms", tok=tok)
    prof = call("/_matrix/client/v3/profile/" + urllib.parse.quote(uid))
    print(u, uid, prof, len(j.get("joined_rooms", [])))
    for rid in j.get("joined_rooms", [])[:10]:
        n = call("/_matrix/client/v3/rooms/%s/state/m.room.name" % urllib.parse.quote(rid), tok=tok)
        print("  ", rid[:12], n.get("name"))
    open(r"C:\Users\min\parley-secrets\seed_%s.tok" % u, "w").write(tok)
