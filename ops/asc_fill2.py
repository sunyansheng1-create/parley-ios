import sys, json; sys.path.insert(0,"tools")
import asc
exec(open("ops/asc_fill.py", encoding="utf8").read().split("step = sys.argv")[0])
tryapi("version loc en", "/v1/appStoreVersionLocalizations", "POST", {"data": {"type": "appStoreVersionLocalizations", "attributes": dict(locale="en-US", description=EN["desc"], keywords=EN["kw"], promotionalText=EN["promo"], **URLS), "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": VID}}}}})
# build: newest VALID build
b = asc.api(f"/v1/builds?filter[app]={APP}&sort=-uploadedDate&limit=1")["data"][0]
print("latest build", b["attributes"]["version"], b["attributes"]["processingState"])
tryapi("select build", f"/v1/appStoreVersions/{VID}/relationships/build", "PATCH", {"data": {"type": "builds", "id": b["id"]}})
# availability: all territories except CHN
ts = []
url = "/v1/territories?limit=200"
r = asc.api(url); ts = [t["id"] for t in r["data"]]
print("territories", len(ts), "CHN" in ts)
keep = [t for t in ts if t != "CHN"]
tryapi("availability", "/v2/appAvailabilities", "POST", {"data": {"type": "appAvailabilities", "attributes": {"availableInNewTerritories": False},
  "relationships": {"app": {"data": {"type": "apps", "id": APP}},
  "territoryAvailabilities": {"data": [{"type": "territoryAvailabilities", "id": "${t%d}" % i} for i in range(len(keep))]}}},
  "included": [{"type": "territoryAvailabilities", "id": "${t%d}" % i, "attributes": {"available": True},
     "relationships": {"territory": {"data": {"type": "territories", "id": t}}}} for i, t in enumerate(keep)]})
