docker logs --since ${1:-10m} matrix-caddy-1 2>&1 | grep 'handled request' | grep -E 'Dalvik|okhttp|matrix-rust-sdk' | python3 -c '
import sys, json, datetime
last = None
rows = []
for l in sys.stdin:
    try:
        t = datetime.datetime.strptime(l[:23], "%Y/%m/%d %H:%M:%S.%f") + datetime.timedelta(hours=8)
        j = json.loads(l[l.index("{"):])
    except Exception: continue
    r = j.get("request", {})
    ua = (r.get("headers", {}).get("User-Agent") or [""])[0]
    kind = "poll" if "/call/v1/pending" in r.get("uri", "") else ("sync" if "sync" in r.get("uri", "") or "msc3575" in r.get("uri", "") else "other")
    rows.append((t, kind, ua[:12]))
# compress: print only where the gap to the previous request of the same kind is > 10 s, plus counts
prev = {}
for t, k, ua in rows:
    p = prev.get(k)
    if p is None or (t - p).total_seconds() > 10:
        print(t.strftime("%H:%M:%S"), k, ua, "" if p is None else "(gap %ds)" % (t - p).total_seconds())
    prev[k] = t
print("total", len(rows), "requests; last:", rows[-1][0].strftime("%H:%M:%S") if rows else "-")
'
date
