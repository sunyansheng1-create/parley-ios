import json, os, urllib.request, urllib.parse
HS = "https://matrix.koifortune.top"
PW = os.environ["PW"]
ex = json.load(open("/root/seed_extra.json"))
acc = {"parley_review": ("林晓", PW), "parley_demo": ("陈思远", PW), "parley_amy": ("苏晴", ex["parley_amy"]), "parley_ben": ("王浩", ex["parley_ben"])}
q = urllib.parse.quote
def call(path, method="GET", data=None, tok=None):
    req = urllib.request.Request(HS + path, method=method, data=json.dumps(data).encode() if data is not None else None,
        headers={"Content-Type": "application/json", **({"Authorization": "Bearer " + tok} if tok else {})})
    try:
        with urllib.request.urlopen(req, timeout=60) as r: return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e: return {"_err": e.code, "body": e.read().decode()[:200]}
for u, (name, pw) in acc.items():
    r = call("/_matrix/client/v3/login", "POST", {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": u}, "password": pw})
    t, uid = r["access_token"], r["user_id"]
    for rid in call("/_matrix/client/v3/joined_rooms", tok=t)["joined_rooms"]:
        r2 = call("/_matrix/client/v3/rooms/%s/state/m.room.member/%s" % (q(rid), q(uid)), "PUT", {"membership": "join", "displayname": name}, t)
        print(u, rid[:10], "ok" if "event_id" in r2 else r2)
