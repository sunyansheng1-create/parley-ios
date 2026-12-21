import json, re, glob, os
base = r"C:\Users\min\.cursor\projects\c-Users-min-AppData-Local-Temp-proxy-portal\agent-transcripts"
for f in glob.glob(base + r"\*\*.jsonl"):
    for line in open(f, encoding="utf-8", errors="ignore"):
        if not re.search(r"namesilo|dnsowl", line, re.I):
            continue
        try:
            o = json.loads(line)
        except Exception:
            continue
        if o.get("role") != "user":
            continue
        txt = json.dumps(o, ensure_ascii=False)
        for m in re.finditer(r"(?i).{0,120}(namesilo|dnsowl).{0,160}", txt):
            s = re.sub(r"(?i)(密码|password|pwd|pass|api ?key)[\s:：=是为\"']*\S{4,}", r"\1:***", m.group(0))
            print(os.path.basename(f)[:8], s[:300])
            break
