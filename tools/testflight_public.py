"""Set up TestFlight beta info + public link group and submit build for Beta App Review."""
import json, sys
sys.path.insert(0, __import__("os").path.dirname(__file__))
import asc

APP = "6848028742"
BUILD = sys.argv[1]  # build id
pw = [l.split(": ", 1)[1].strip() for l in open(r"C:\Users\min\parley-secrets\demo-accounts.txt") if l.startswith("password")][0]

# 1. beta app info (localization)
try:
    asc.api("/v1/betaAppLocalizations", "POST", {"data": {"type": "betaAppLocalizations", "attributes": {
        "locale": "zh-Hans",
        "description": "Parley 是团队内部使用的即时沟通与文件传输应用，支持单聊、群聊、图片与文件发送，以及新消息推送。",
        "feedbackEmail": "cert@hkkaifu.com",
        "privacyPolicyUrl": "https://im.koifortune.top/privacy",
        "marketingUrl": "https://im.koifortune.top/"},
        "relationships": {"app": {"data": {"type": "apps", "id": APP}}}}})
    print("localization created")
except SystemExit:
    print("localization exists/failed (continuing)")

# 2. review details
asc.api(f"/v1/betaAppReviewDetails/{APP}", "PATCH", {"data": {"type": "betaAppReviewDetails", "id": APP, "attributes": {
    "contactFirstName": "木友", "contactLastName": "张", "contactPhone": "+8615622893770",
    "contactEmail": "cert@hkkaifu.com",
    "demoAccountRequired": True, "demoAccountName": "parley_review", "demoAccountPassword": pw,
    "notes": "Parley is an internal team chat app. Log in with the demo account (homeserver is preconfigured). "
             "A second account parley_demo (same password) can be used to start a direct chat."}}})
print("review details set")

# 3. build: what's new
asc.api("/v1/betaBuildLocalizations", "POST", {"data": {"type": "betaBuildLocalizations", "attributes": {
    "locale": "zh-Hans", "whatsNew": "首个测试版本：登录、单聊/群聊、图片与文件发送、新消息推送。"},
    "relationships": {"build": {"data": {"type": "builds", "id": BUILD}}}}})
print("whats new set")

# 4. public group
g = asc.api("/v1/betaGroups", "POST", {"data": {"type": "betaGroups", "attributes": {
    "name": "Public", "isInternalGroup": False, "publicLinkEnabled": True,
    "publicLinkLimitEnabled": True, "publicLinkLimit": 100, "feedbackEnabled": True},
    "relationships": {"app": {"data": {"type": "apps", "id": APP}}}}})
gid = g["data"]["id"]
print("group", gid, g["data"]["attributes"].get("publicLink"))
asc.api(f"/v1/betaGroups/{gid}/relationships/builds", "POST", {"data": [{"type": "builds", "id": BUILD}]})
print("build added to group")

# 5. submit for beta review
r = asc.api("/v1/betaAppReviewSubmissions", "POST", {"data": {"type": "betaAppReviewSubmissions",
    "relationships": {"build": {"data": {"type": "builds", "id": BUILD}}}}})
print("submitted:", r["data"]["attributes"])
g = asc.api(f"/v1/betaGroups/{gid}")
print("PUBLIC LINK:", g["data"]["attributes"].get("publicLink"))
