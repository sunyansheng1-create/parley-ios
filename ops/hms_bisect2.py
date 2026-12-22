"""Same bisect as hms_bisect.py but as HMS *test messages* (target_user_type=1), required for apps not yet on AppGallery."""
import os, sys, time, json
os.environ.setdefault("LIVEKIT_YAML", "/opt/matrix/livekit.yaml")
sys.path.insert(0, "/opt/parley-gateway")
import call_service as cs

user = sys.argv[1]
dev, tok = list(cs.hms.get(user, {}).items())[-1]
print("target", user, dev, tok[:8], flush=True)


def send(label, android, data=None):
    at = cs._hms_access_token()
    msg = {"android": dict(android, target_user_type=1), "token": [tok]}
    if data is not None:
        msg["data"] = data
    r = cs._http.post("https://push-api.cloud.huawei.com/v1/%s/messages:send" % cs._hms_cfg["app"],
                      headers={"Authorization": "Bearer " + at}, json={"validate_only": False, "message": msg})
    print(time.strftime("%H:%M:%S"), label, r.json(), flush=True)


send("A' test-message plain notification", {"urgency": "HIGH", "ttl": "300s", "notification": {
    "title": "测试A2：测试消息", "body": "出现这条，说明已解决", "click_action": {"type": 3}}})
time.sleep(8)
send("C' test-message data", {"urgency": "HIGH", "ttl": "300s"}, json.dumps({"type": "test2"}))
time.sleep(8)
send("B' test-message call channel", {"urgency": "HIGH", "ttl": "300s", "notification": {
    "title": "测试B2：来电渠道", "body": "应该有铃声", "channel_id": "calls3", "importance": "HIGH",
    "visibility": "PUBLIC", "notify_id": 2002, "click_action": {"type": 3}}})
print("done", flush=True)
