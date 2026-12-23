import sys; sys.path.insert(0,"tools")
import asc
b = asc.api("/v1/builds?filter[app]=6848028742&sort=-uploadedDate&limit=6&include=buildBetaDetail,preReleaseVersion")
inc = {(i["type"],i["id"]):i["attributes"] for i in b.get("included",[])}
for x in b["data"]:
    a = x["attributes"]; r = x["relationships"]
    bd = r.get("buildBetaDetail",{}).get("data"); pv = r.get("preReleaseVersion",{}).get("data")
    print(a["version"], a["uploadedDate"], a["processingState"], "expired" if a["expired"] else "", inc.get(("buildBetaDetails",bd["id"]),{}) if bd else "", inc.get(("preReleaseVersions",pv["id"]),{}).get("version") if pv else "")
s = asc.api("/v1/betaAppReviewSubmissions?filter[build]=" + b["data"][0]["id"])
print([d["attributes"] for d in s["data"]])
