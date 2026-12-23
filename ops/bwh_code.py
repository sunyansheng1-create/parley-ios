import imaplib, email, re, sys
from email.header import decode_header
pw = sys.argv[1]
for host in ("imap.qq.com",):
    try:
        im = imaplib.IMAP4_SSL(host, 993, timeout=20)
        im.login("13046093@qq.com", pw)
        im.select("INBOX")
        typ, data = im.search(None, "ALL")
        ids = data[0].split()[-6:]
        print("ok", host, len(ids))
        for i in reversed(ids):
            typ, md = im.fetch(i, "(RFC822)")
            msg = email.message_from_bytes(md[0][1])
            s = "".join((p.decode(e or "utf-8", "replace") if isinstance(p, bytes) else p) for p, e in decode_header(msg.get("Subject", "")))
            body = ""
            for part in msg.walk():
                if part.get_content_type() in ("text/plain", "text/html"):
                    body += part.get_payload(decode=True).decode("utf-8", "replace")
            print(msg.get("Date", ""), "|", s[:70], "|", re.findall(r"\b\d{6}\b", body)[:3])
        im.logout()
        break
    except Exception as e:
        print("fail", host, type(e).__name__, e)
