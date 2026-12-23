"""Send 4 notification-message variants to every registered token of a user, 25 s apart (kill-state delivery test)."""
import os, sys, time
os.environ.setdefault("LIVEKIT_YAML", "/opt/matrix/livekit.yaml")
sys.path.insert(0, "/opt/parley-gateway")
import call_service as cs
user = sys.argv[1]
toks = list(cs.hms.get(user, {}).values())
print("tokens", [t[-6:] for t in toks], flush=True)
def send(label, android):
    at = cs._hms_access_token()
    r = cs._http.post("https://push-api.cloud.huawei.com/v1/%s/messages:send" % cs._hms_cfg["app"],
                      headers={"Authorization": "Bearer " + at},
                      json={"validate_only": False, "message": {"android": android, "token": toks}})
    print(time.strftime("%H:%M:%S"), label, r.json().get("code"), r.json().get("msg"), flush=True)
def n(title, **kw):
    d = {"title": title, "body": "划掉应用后的送达测试", "channel_id": "calls3", "importance": "HIGH", "visibility": "PUBLIC",
         "notify_id": 3000 + len(title), "click_action": {"type": 3}}
    d.update(kw); return d
send("V1", {"urgency": "HIGH", "ttl": "120s", "category": "VOIP", "notification": n("V1 VOIP+来电渠道")})
time.sleep(25)
send("V2", {"urgency": "HIGH", "ttl": "120s", "category": "IM", "notification": n("V2 IM类+来电渠道")})
time.sleep(25)
send("V3", {"urgency": "HIGH", "ttl": "120s", "notification": n("V3 无分类+来电渠道")})
time.sleep(25)
send("V4", {"urgency": "HIGH", "ttl": "120s", "target_user_type": 1, "category": "VOIP", "notification": n("V4 测试消息+VOIP")})
print("done", flush=True)
