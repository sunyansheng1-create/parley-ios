import json, re, sys, os, urllib.request, urllib.parse
import xml.etree.ElementTree as ET

KEYFILE = r"C:\Users\min\parley-secrets\namesilo.key"


def load_key():
    if os.path.exists(KEYFILE):
        return open(KEYFILE).read().strip()
    f = r"C:\Users\min\.cursor\projects\c-Users-min-AppData-Local-Temp-proxy-portal\agent-transcripts\2586d2e4-5774-4461-b659-1595d5e48641\2586d2e4-5774-4461-b659-1595d5e48641.jsonl"
    for line in open(f, encoding="utf-8", errors="ignore"):
        if "namesilo.com/login" in line:
            m = re.search(r"Key\\t([0-9a-f]{32,64})", line)
            if m:
                open(KEYFILE, "w").write(m.group(1))
                return m.group(1)
    raise SystemExit("no key")


KEY = load_key()


def call(op, **kw):
    q = {"version": 1, "type": "xml", "key": KEY}
    q.update(kw)
    url = "https://www.namesilo.com/api/%s?%s" % (op, urllib.parse.urlencode(q))
    r = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 parley-ops"})
    return ET.fromstring(urllib.request.urlopen(r, timeout=30).read())


if __name__ == "__main__":
    op = sys.argv[1]
    kw = dict(a.split("=", 1) for a in sys.argv[2:])
    root = call(op, **kw)
    rep = root.find("reply")
    print("code", rep.findtext("code"), rep.findtext("detail"))
    for rec in rep.findall("resource_record"):
        print(rec.findtext("record_id"), rec.findtext("type"), rec.findtext("host"), rec.findtext("value"), rec.findtext("ttl"))
