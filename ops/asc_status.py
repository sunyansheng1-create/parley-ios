import sys; sys.path.insert(0,"tools")
import asc
a = asc.api("/v1/apps/6848028742")["data"]["attributes"]
print({k:a.get(k) for k in ("name","bundleId","primaryLocale","contentRightsDeclaration","isOrEverWasMadeForKids")})
v = asc.api("/v1/apps/6848028742/appStoreVersions?limit=5")
for x in v["data"]: print("ver", x["attributes"]["versionString"], x["attributes"]["appStoreState"], x["attributes"]["releaseType"])
i = asc.api("/v1/apps/6848028742/appInfos")
for x in i["data"]: print("info", x["attributes"].get("appStoreState"), x["attributes"].get("appStoreAgeRating"))
try:
    t = asc.api("/v1/apps/6848028742/appPriceSchedule")
    print("price ok")
except SystemExit: print("no price schedule")
