import glob, re
base = r"C:\Users\min\.cursor\projects\c-Users-min-AppData-Local-Temp-proxy-portal\agent-transcripts\2586d2e4-5774-4461-b659-1595d5e48641\2586d2e4-5774-4461-b659-1595d5e48641.jsonl"
n = 0
for line in open(base, encoding="utf-8", errors="ignore"):
    if "imaplib" in line and "Bandwagon" in line:
        i = line.find("imaplib")
        t = line[max(0, i - 300):i + 1200]
        t = re.sub(r"(?i)(pass(word)?\s*[=:,(]\s*['\"\\]*)[^'\"\\\s,)]+", r"\1<R>", t)
        print(t.replace("\\n", "\n"))
        print("=====")
        n += 1
        if n >= 1:
            break
