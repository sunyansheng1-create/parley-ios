import sys; sys.path.insert(0,"tools")
import asc
VID="dc6f9f82-bda3-43f7-8729-1f19599d8d72"
for loc in asc.api(f"/v1/appStoreVersions/{VID}/appStoreVersionLocalizations")["data"]:
    for s in asc.api(f"/v1/appStoreVersionLocalizations/{loc['id']}/appScreenshotSets")["data"]:
        shots = asc.api(f"/v1/appScreenshotSets/{s['id']}/appScreenshots")["data"]
        print(loc["attributes"]["locale"], s["attributes"]["screenshotDisplayType"], [(x["attributes"]["fileName"], x["attributes"]["assetDeliveryState"]["state"]) for x in shots])
