import sys, json; sys.path.insert(0,"tools")
import asc
APP="6848028742"
try:
    s = asc.api(f"/v1/apps/{APP}/appPriceSchedule"); sid = s["data"]["id"]; print("schedule", sid)
    m = asc.api(f"/v1/appPriceSchedules/{sid}/manualPrices?include=appPricePoint&limit=10")
    print("manual", len(m["data"]), [i["attributes"] for i in m.get("included", [])][:3])
    b = asc.api(f"/v1/appPriceSchedules/{sid}/baseTerritory"); print("base", b["data"]["id"])
except SystemExit: print("no schedule")
