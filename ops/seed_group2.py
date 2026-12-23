import json, os, time, secrets, urllib.request, urllib.parse
HS = "https://matrix.koifortune.top"
PW = os.environ["PW"]
ex = json.load(open("/root/seed_extra.json"))
acc = {"parley_review": PW, "parley_demo": PW, "parley_amy": ex["parley_amy"], "parley_ben": ex["parley_ben"]}
q = urllib.parse.quote
def call(path, method="GET", data=None, tok=None):
    req = urllib.request.Request(HS + path, method=method, data=json.dumps(data).encode() if data is not None else None,
        headers={"Content-Type": "application/json", **({"Authorization": "Bearer " + tok} if tok else {})})
    try:
        with urllib.request.urlopen(req, timeout=60) as r: return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e: return {"_err": e.code, "body": e.read().decode()[:200]}
S = {}
for u, pw in acc.items():
    r = call("/_matrix/client/v3/login", "POST", {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": u}, "password": pw})
    S[u] = (r["access_token"], r["user_id"])
# leave old hiking group
for u, (t, uid) in S.items():
    for rid in call("/_matrix/client/v3/joined_rooms", tok=t)["joined_rooms"]:
        n = call("/_matrix/client/v3/rooms/%s/state/m.room.name" % q(rid), tok=t).get("name")
        if n == "周末徒步小队":
            call("/_matrix/client/v3/rooms/%s/leave" % q(rid), "POST", {}, t); call("/_matrix/client/v3/rooms/%s/forget" % q(rid), "POST", {}, t)
def send(u, rid, text):
    call("/_matrix/client/v3/rooms/%s/send/m.room.message/%s" % (q(rid), secrets.token_hex(6)), "PUT", {"msgtype": "m.text", "body": text}, S[u][0]); time.sleep(0.5)
R, D, A, B = "parley_review", "parley_demo", "parley_amy", "parley_ben"
rid = call("/_matrix/client/v3/createRoom", "POST", {"invite": [S[R][1], S[A][1], S[B][1]], "preset": "private_chat", "name": "周末徒步小队"}, S[D][0])["room_id"]
for u in (R, A, B): call("/_matrix/client/v3/join/%s" % q(rid), "POST", {}, S[u][0])
for u, m in [(B, "这周六去香山怎么样？天气预报是晴天 ☀️"), (R, "好呀，我可以！几点出发？"), (B, "早上 8 点香山地铁站见，我带午饭和水"),
             (R, "好的，我负责拍照 📷"), (B, "那就定了，周六见 👍"), (R, "收到！")]: send(u, rid, m)
print("done", rid[:10])
