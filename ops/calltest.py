import json, re, time, urllib.request

HS = "https://matrix.koifortune.top"
CALL = "https://im.koifortune.top/call/v1"
txt = open(r"C:\Users\min\parley-secrets\demo-accounts.txt").read()
users = re.search(r"users:\s*(\S+),\s*(\S+)", txt).groups()
pw = re.search(r"password:\s*(\S+)", txt).group(1)


def req(url, data=None, tok=None, method=None):
    r = urllib.request.Request(url, data=json.dumps(data).encode() if data is not None else None, method=method)
    r.add_header("Content-Type", "application/json")
    if tok:
        r.add_header("Authorization", "Bearer " + tok)
    t = time.time()
    try:
        with urllib.request.urlopen(r, timeout=20) as f:
            return f.status, json.loads(f.read() or b"{}"), time.time() - t
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}"), time.time() - t


toks = {}
for u in users:
    s, j, dt = req(HS + "/_matrix/client/v3/login", {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": u}, "password": pw})
    print("login", u, s, "%.1fs" % dt)
    toks[u] = (j.get("access_token"), j.get("user_id"))

a, b = users
print("health", req(CALL + "/health")[0] if False else "")
s, j, dt = req(CALL + "/invite", {"callee": toks[b][1], "room_id": ""}, toks[a][0])
print("invite", s, {k: (v if k in ("error", "push", "call_id") else "...") for k, v in j.items()}, "%.1fs" % dt)
if j.get("call_id"):
    cid = j["call_id"]
    print("end", req(CALL + "/%s/end" % cid, {}, toks[a][0])[:2])
