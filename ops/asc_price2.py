import sys, json; sys.path.insert(0,"tools")
import asc
APP="6848028742"
pp = asc.api(f"/v1/apps/{APP}/appPricePoints?filter[territory]=USA&limit=5")
free = [p for p in pp["data"] if p["attributes"].get("customerPrice") in ("0", "0.0", "0.00", 0)] or pp["data"][:1]
print("free point", free[0]["id"], free[0]["attributes"])
r = asc.api("/v1/appPriceSchedules", "POST", {"data": {"type": "appPriceSchedules", "relationships": {
  "app": {"data": {"type": "apps", "id": APP}},
  "baseTerritory": {"data": {"type": "territories", "id": "USA"}},
  "manualPrices": {"data": [{"type": "appPrices", "id": "${p1}"}]}}},
  "included": [{"type": "appPrices", "id": "${p1}", "attributes": {"startDate": None},
    "relationships": {"appPricePoint": {"data": {"type": "appPricePoints", "id": free[0]["id"]}}}}]})
print("price set")
