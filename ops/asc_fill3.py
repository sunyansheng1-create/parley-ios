import sys, json; sys.path.insert(0,"tools")
import asc
exec(open("ops/asc_fill.py", encoding="utf8").read().split("step = sys.argv")[0])
l = [x for x in asc.api(f"/v1/appStoreVersions/{VID}/appStoreVersionLocalizations")["data"] if x["attributes"]["locale"] == "en-US"][0]
tryapi("version loc en patch", f"/v1/appStoreVersionLocalizations/{l['id']}", "PATCH", {"data": {"type": "appStoreVersionLocalizations", "id": l["id"], "attributes": dict(description=EN["desc"], keywords=EN["kw"], promotionalText=EN["promo"], **URLS)}})
ts = [t["id"] for t in asc.api("/v1/territories?limit=200")["data"]]
tryapi("availability", "/v2/appAvailabilities", "POST", {"data": {"type": "appAvailabilities", "attributes": {"availableInNewTerritories": False},
  "relationships": {"app": {"data": {"type": "apps", "id": APP}},
  "territoryAvailabilities": {"data": [{"type": "territoryAvailabilities", "id": "${t%d}" % i} for i in range(len(ts))]}}},
  "included": [{"type": "territoryAvailabilities", "id": "${t%d}" % i, "attributes": {"available": t != "CHN"},
     "relationships": {"territory": {"data": {"type": "territories", "id": t}}}} for i, t in enumerate(ts)]})
