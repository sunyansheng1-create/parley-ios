import sys, json; sys.path.insert(0,"tools")
import asc
APP="6848028742"
def g(p):
    try: return asc.api(p)
    except SystemExit: return {"_err": p}
ver = g(f"/v1/apps/{APP}/appStoreVersions")["data"][0]; vid = ver["id"]; print("version", vid, ver["attributes"])
for l in g(f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]: print("vloc", l["id"], {k:(v[:50] if isinstance(v,str) else v) for k,v in l["attributes"].items()})
print("build", g(f"/v1/appStoreVersions/{vid}/build").get("data",{}) and "set")
info = g(f"/v1/apps/{APP}/appInfos")["data"][0]; iid = info["id"]; print("appInfo", iid, info["attributes"])
for l in g(f"/v1/appInfos/{iid}/appInfoLocalizations")["data"]: print("iloc", l["id"], l["attributes"])
print("age", json.dumps(g(f"/v1/appInfos/{iid}/ageRatingDeclaration")["data"], ensure_ascii=False)[:1500])
print("cats", g(f"/v1/appInfos/{iid}/primaryCategory").get("data",{}).get("id"), g(f"/v1/appInfos/{iid}/secondaryCategory").get("data",{}) and "sec")
print("review", g(f"/v1/appStoreVersions/{vid}/appStoreReviewDetail").get("data",{}).get("attributes"))
print("price", json.dumps(g(f"/v1/apps/{APP}/appPriceSchedule/manualPrices?include=appPricePoint")["data"], ensure_ascii=False)[:400])
av = g(f"/v2/appAvailabilities/{APP}"); print("avail", json.dumps(av)[:300])
t = g(f"/v2/appAvailabilities/{APP}/territoryAvailabilities?limit=200")
print("territories", len(t.get("data",[])))
