import sys, json; sys.path.insert(0,"tools")
import asc
APP="6848028742"
a = asc.api(f"/v2/appAvailabilities/{APP}/territoryAvailabilities?limit=200&include=territory")
d = a["data"]; print("total", len(d), "available", sum(1 for x in d if x["attributes"]["available"]))
for x in d:
    if x["relationships"]["territory"]["data"]["id"] == "CHN": print("CHN", x["attributes"])
try:
    p = asc.api(f"/v1/apps/{APP}/appPriceSchedule/manualPrices?include=appPricePoint&limit=5"); print("manual prices:", len(p["data"]))
    for i in p.get("included", [])[:2]: print(i["attributes"])
except SystemExit: print("price fetch failed")
