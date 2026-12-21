import json, sys, time, urllib.request

def post(body):
    r = urllib.request.Request("https://api.globalping.io/v1/measurements", data=json.dumps(body).encode(),
                               headers={"Content-Type": "application/json", "User-Agent": "parley-check"})
    try:
        return json.loads(urllib.request.urlopen(r, timeout=30).read())
    except urllib.error.HTTPError as e:
        return {"error": e.read().decode()[:300]}

def get(id):
    for _ in range(30):
        j = json.loads(urllib.request.urlopen("https://api.globalping.io/v1/measurements/" + id, timeout=30).read())
        if j.get("status") != "in-progress":
            return j
        time.sleep(2)
    return j

def run(label, body):
    m = post(body)
    if "id" not in m:
        print(label, "ERR", m)
        return
    j = get(m["id"])
    for r in j.get("results", []):
        p = r["probe"]
        res = r["result"]
        if body["type"] == "http":
            out = (res.get("statusCode"), res.get("status"), (res.get("rawOutput") or "")[:0], res.get("tls", {}).get("error") if res.get("tls") else None)
        else:
            out = (res.get("status"), (res.get("rawOutput") or "").strip().splitlines()[-2:] if body["type"] == "ping" else "")
        print(label, p["country"], p.get("city"), p.get("network"), out)

loc = [{"country": "CN", "limit": 6}]
run("https im ", {"type": "http", "target": "im.koifortune.top", "locations": loc,
                  "measurementOptions": {"request": {"path": "/call/v1/health"}, "protocol": "HTTPS"}})
run("https chat", {"type": "http", "target": "chat.koifortune.top", "locations": loc, "measurementOptions": {"protocol": "HTTPS"}})
run("https mx ", {"type": "http", "target": "matrix.koifortune.top", "locations": loc,
                  "measurementOptions": {"request": {"path": "/_matrix/client/versions"}, "protocol": "HTTPS"}})
run("ping BWH ", {"type": "ping", "target": "74.82.193.227", "locations": loc})
run("ping ALI ", {"type": "ping", "target": "47.74.40.93", "locations": loc})
