"""Bisect Huawei push delivery to the phone: A plain notification, B notification on our call channel, C data message."""
import os, sys, time, json
os.environ.setdefault("LIVEKIT_YAML", "/opt/matrix/livekit.yaml")
sys.path.insert(0, "/opt/parley-gateway")
import call_service as cs

user = sys.argv[1]
toks = list(cs.hms.get(user, {}).items())
dev, tok = toks[-1]
print("target", user, dev, tok[:8], "of", len(toks), "tokens", flush=True)


def send(label, message):
    at = cs._hms_access_token()
    message = dict(message, token=[tok])
    r = cs._http.post("https://push-api.cloud.huawei.com/v1/%s/messages:send" % cs._hms_cfg["app"],
                      headers={"Authorization": "Bearer " + at},
                      json={"validate_only": False, "message": message})
    print(time.strftime("%H:%M:%S"), label, r.json(), flush=True)


send("A plain notification", {"android": {"urgency": "HIGH", "ttl": "300s", "notification": {
    "title": "测试A：普通通知", "body": "只要这条出现，说明华为推送能送到手机", "click_action": {"type": 3}}}})
time.sleep(45)
send("B call-channel notification", {"android": {"urgency": "HIGH", "ttl": "300s", "notification": {
    "title": "测试B：来电渠道通知", "body": "应该有铃声", "channel_id": "calls3", "importance": "HIGH",
    "visibility": "PUBLIC", "notify_id": 2002, "click_action": {"type": 3}}}})
time.sleep(45)
send("C data message", {"data": json.dumps({"type": "test"}), "android": {"urgency": "HIGH", "ttl": "300s"}})
print("done", flush=True)
