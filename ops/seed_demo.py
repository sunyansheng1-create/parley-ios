import json, os, sys, time, secrets, urllib.request, urllib.parse
HS = "http://127.0.0.1:8008"
HS = os.environ.get("HS", "https://matrix.koifortune.top")
PW = os.environ["PW"]
def call(path, method="GET", data=None, tok=None):
    req = urllib.request.Request(HS + path, method=method, data=json.dumps(data).encode() if data is not None else None,
        headers={"Content-Type": "application/json", **({"Authorization": "Bearer " + tok} if tok else {})})
    try:
        with urllib.request.urlopen(req, timeout=60) as r: return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e: return {"_err": e.code, "body": e.read().decode()[:300]}
q = urllib.parse.quote
def login(u, pw):
    r = call("/_matrix/client/v3/login", "POST", {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": u}, "password": pw, "initial_device_display_name": "seed"})
    return r.get("access_token"), r.get("user_id"), r
people = {"parley_review": ("林晓", PW), "parley_demo": ("陈思远", PW)}
extra = {"parley_amy": "苏晴", "parley_ben": "王浩"}
sec = r"/root/seed_extra.json"
ex = json.load(open(sec)) if os.path.exists(sec) else {}
for u, name in extra.items():
    if u not in ex:
        pw = secrets.token_urlsafe(14)
        r0 = call("/_matrix/client/v3/register", "POST", {"username": u, "password": pw, "auth": {"type": "m.login.dummy"}})
        sess = json.loads(r0["body"])["session"] if "body" in r0 else None
        r = call("/_matrix/client/v3/register", "POST", {"username": u, "password": pw, "auth": {"type": "m.login.registration_token", "token": os.environ["RT"], "session": sess}, "initial_device_display_name": "seed"})
        print("register", u, "ok" if "user_id" in r else r)
        if "user_id" in r: ex[u] = pw
    if u in ex: people[u] = (name, ex[u])
json.dump(ex, open(sec, "w"))
S = {}
for u, (name, pw) in people.items():
    t, uid, r = login(u, pw)
    if not t: print("login fail", u, r); continue
    S[u] = (t, uid)
    call("/_matrix/client/v3/profile/%s/displayname" % q(uid), "PUT", {"displayname": name}, t)
print("sessions", list(S))
# leave old rooms
for u in ("parley_review", "parley_demo"):
    t, uid = S[u]
    for rid in call("/_matrix/client/v3/joined_rooms", tok=t).get("joined_rooms", []):
        call("/_matrix/client/v3/rooms/%s/leave" % q(rid), "POST", {}, t)
        call("/_matrix/client/v3/rooms/%s/forget" % q(rid), "POST", {}, t)
def send(u, rid, text):
    t, _ = S[u]
    call("/_matrix/client/v3/rooms/%s/send/m.room.message/%s" % (q(rid), secrets.token_hex(6)), "PUT", {"msgtype": "m.text", "body": text}, t)
    time.sleep(0.4)
def mk(creator, others, name, direct):
    t, _ = S[creator]
    body = {"invite": [S[o][1] for o in others if o in S], "preset": "trusted_private_chat" if direct else "private_chat", "is_direct": direct}
    if name: body["name"] = name
    rid = call("/_matrix/client/v3/createRoom", "POST", body, t)["room_id"]
    for o in others:
        if o in S: call("/_matrix/client/v3/join/%s" % q(rid), "POST", {}, S[o][0])
    return rid
R, D, A, B = "parley_review", "parley_demo", "parley_amy", "parley_ben"
# 1: group trip (older)
g1 = mk(D, [R, A, B], "周末徒步小队", False)
for u, m in [(A, "这周六去香山怎么样？天气预报是晴天 ☀️"), (B, "可以！我早上 8 点能到地铁口"), (D, "我带午饭和水，大家带好外套"), (R, "好的，我负责拍照 📷"),
             (A, "那就定了，周六 8 点香山地铁站见"), (B, "收到 👍")]: send(u, g1, m)
# 2: project group
g2 = mk(R, [D, A], "产品设计讨论", False)
for u, m in [(R, "新版首页的设计稿已经上传了，大家看看"), (A, "整体很清爽，底部按钮可以再大一点"), (D, "同意，另外深色模式也要检查一下"),
             (R, "好的，我今天下午改完再发一版"), (D, "辛苦了！明天上午 10 点过一遍")]: send(u, g2, m)
# 3: direct chat (latest, unread for review)
d1 = mk(D, [R], None, True)
for u, m in [(R, "思远，周五的会议改到几点了？"), (D, "改到下午 3 点了，会议室不变"), (R, "好，我准备一下材料"), (D, "对了，晚上一起吃饭吗？我知道一家不错的火锅店 🍲"),
             (R, "好呀！几点？"), (D, "7 点，我订位置。到时候发你地址")]: send(u, d1, m)
# 4: direct chat with Amy
d2 = mk(A, [R], None, True)
for u, m in [(A, "你好，上次的资料收到了，谢谢！"), (R, "不客气～有问题随时说"), (A, "周末见 😊")]: send(u, d2, m)
print("done")

