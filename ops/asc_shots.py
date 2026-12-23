"""Upload screenshots (shots/<device>/N_name.png) to both localizations of the 1.0 version."""
import sys, os, glob, hashlib, json, urllib.request
sys.path.insert(0, "tools")
import asc
VID = "dc6f9f82-bda3-43f7-8729-1f19599d8d72"
TYPES = {"iphone": sys.argv[1] if len(sys.argv) > 1 else "APP_IPHONE_67", "ipad": sys.argv[2] if len(sys.argv) > 2 else "APP_IPAD_PRO_3GEN_129"}
ORDER = ["1_chats", "2_chat_chen", "3_chat_su", "4_settings", "5_login"]

def put_chunks(ops, data):
    for op in ops:
        chunk = data[op["offset"]: op["offset"] + op["length"]]
        req = urllib.request.Request(op["url"], data=chunk, method=op["method"], headers={h["name"]: h["value"] for h in op["requestHeaders"]})
        urllib.request.urlopen(req, timeout=120).read()

locs = asc.api(f"/v1/appStoreVersions/{VID}/appStoreVersionLocalizations")["data"]
for loc in locs:
    lid = loc["id"]; print("locale", loc["attributes"]["locale"])
    sets = asc.api(f"/v1/appStoreVersionLocalizations/{lid}/appScreenshotSets")["data"]
    for dev, dtype in TYPES.items():
        if os.environ.get("ONLY") and dev != os.environ["ONLY"]: continue
        files = [f for n in ORDER for f in glob.glob(f"shots/{dev}/{n}.png")]
        if not files: continue
        s = next((x for x in sets if x["attributes"]["screenshotDisplayType"] == dtype), None)
        if s:  # clear old
            for sh in asc.api(f"/v1/appScreenshotSets/{s['id']}/appScreenshots")["data"]:
                asc.api(f"/v1/appScreenshots/{sh['id']}", "DELETE")
        else:
            s = asc.api("/v1/appScreenshotSets", "POST", {"data": {"type": "appScreenshotSets", "attributes": {"screenshotDisplayType": dtype},
                "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": lid}}}}})["data"]
        for f in files:
            data = open(f, "rb").read()
            r = asc.api("/v1/appScreenshots", "POST", {"data": {"type": "appScreenshots", "attributes": {"fileName": os.path.basename(f), "fileSize": len(data)},
                "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": s["id"]}}}}})["data"]
            put_chunks(r["attributes"]["uploadOperations"], data)
            asc.api(f"/v1/appScreenshots/{r['id']}", "PATCH", {"data": {"type": "appScreenshots", "id": r["id"], "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
            print("  uploaded", dev, os.path.basename(f))


