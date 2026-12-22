"""validate_only check of the HMS notification message (nothing is delivered to the phone)."""
import os, sys, json
os.environ.setdefault("LIVEKIT_YAML", "/opt/matrix/livekit.yaml")
sys.path.insert(0, "/opt/parley-gateway")
import call_service as cs

toks = [(u, d, t) for u, m in cs.hms.items() for d, t in m.items()]
print("hms tokens:", [(u, t[:8]) for u, d, t in toks])
for u, d, t in toks:
    for cat in (True, False):
        android = {"urgency": "HIGH", "ttl": "60s", "notification": {
            "title": "测试", "body": "Parley 语音来电", "channel_id": "calls3", "importance": "HIGH",
            "visibility": "PUBLIC", "notify_id": 2001, "auto_clear": 45000, "foreground_show": False,
            "click_action": {"type": 3}}}
        if cat:
            android["category"] = "VOIP"
        at = cs._hms_access_token()
        r = cs._http.post("https://push-api.cloud.huawei.com/v1/%s/messages:send" % cs._hms_cfg["app"],
                          headers={"Authorization": "Bearer " + at},
                          json={"validate_only": True, "message": {"android": android, "token": [t]}})
        print(u, t[:8], "category" if cat else "no-category", r.json())
