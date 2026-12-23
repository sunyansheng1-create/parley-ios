docker logs --since ${1:-2m} matrix-caddy-1 2>&1 | grep 'handled request' | python3 -c '
import sys, json, collections
rows = []
for l in sys.stdin:
    try: j = json.loads(l[l.index("{"):])
    except Exception: continue
    r = j.get("request", {})
    ua = (r.get("headers", {}).get("User-Agent") or [""])[0][:40]
    path = r.get("uri", "").split("?")[0]
    path = "/".join(path.split("/")[:5])
    rows.append((ua, r.get("host", ""), path, j.get("ts")))
c = collections.Counter((u, h, p) for u, h, p, t in rows)
for (u, h, p), n in c.most_common(14):
    print(n, "|", u, "|", h, "|", p)
'
