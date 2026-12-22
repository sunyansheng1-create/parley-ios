import os, sys, json
os.environ.setdefault("LIVEKIT_YAML", "/opt/matrix/livekit.yaml")
sys.path.insert(0, "/opt/parley-gateway")
import call_service as cs
for u, d in cs.hms.items():
    for dev, t in d.items():
        print(u, dev, t[:8], "...", t[-6:], len(t))
at = cs._hms_access_token()
def send(tok, validate=False):
    r = cs._http.post("https://push-api.cloud.huawei.com/v1/%s/messages:send" % cs._hms_cfg["app"],
        headers={"Authorization": "Bearer " + at},
        json={"validate_only": validate, "message": {"data": "{}", "android": {"urgency":"HIGH","ttl":"60s","target_user_type":1}, "token":[tok]}})
    return r.json()
print("bogus:", send("A"*130))
for u, d in cs.hms.items():
    for dev, t in d.items():
        print("real", dev, send(t))
