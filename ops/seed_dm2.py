import json, os, time, secrets, urllib.request, urllib.parse
HS = "https://matrix.koifortune.top"
ex = json.load(open("/root/seed_extra.json")); PW = os.environ["PW"]
q = urllib.parse.quote
def call(path, method="GET", data=None, tok=None):
    req = urllib.request.Request(HS + path, method=method, data=json.dumps(data).encode() if data is not None else None,
        headers={"Content-Type": "application/json", **({"Authorization": "Bearer " + tok} if tok else {})})
    try:
        with urllib.request.urlopen(req, timeout=60) as r: return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e: return {"_err": e.code, "body": e.read().decode()[:200]}
def login(u, pw):
    r = call("/_matrix/client/v3/login", "POST", {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": u}, "password": pw}); return r["access_token"], r["user_id"]
R = login("parley_review", PW); A = login("parley_amy", ex["parley_amy"])
# find the DM between review and amy
dm = None
for rid in call("/_matrix/client/v3/joined_rooms", tok=R[0])["joined_rooms"]:
    m = call("/_matrix/client/v3/rooms/%s/joined_members" % q(rid), tok=R[0]).get("joined", {})
    n = call("/_matrix/client/v3/rooms/%s/state/m.room.name" % q(rid), tok=R[0]).get("name")
    if A[1] in m and len(m) == 2 and not n: dm = rid
print("dm", dm and dm[:10])
def send(who, text):
    call("/_matrix/client/v3/rooms/%s/send/m.room.message/%s" % (q(dm), secrets.token_hex(6)), "PUT", {"msgtype": "m.text", "body": text}, who[0]); time.sleep(0.5)
for who, t in [(A, "对了，你有空帮我看看明天的演示文稿吗？"), (R, "当然可以，发给我吧"), (A, "我已经放到共享文件夹了，主要是第 3 页的数据图表"),
               (R, "看到了，图表的配色可以再统一一下"), (A, "好主意！我今晚改好 💡"), (R, "没问题，改完告诉我，我再检查一遍"), (A, "谢谢你，周末见 😊")]:
    send(who, t)
print("ok")
