#!/bin/bash
set -e
P=/etc/nginx/stream-sni.conf
if ! grep -q 'stream_sni.log' $P; then
  cp $P $P.bak-streamlog
  python3 - <<'PY'
p = "/etc/nginx/stream-sni.conf"
s = open(p).read()
ins = ("stream {\n    log_format sni '$time_iso8601 $remote_addr sni=$ssl_preread_server_name "
       "st=$status in=$bytes_received out=$bytes_sent t=$session_time';\n"
       "    access_log /var/log/nginx/stream_sni.log sni;\n")
s = s.replace("stream {\n", ins, 1)
open(p, "w").write(s)
PY
fi
nginx -t
systemctl reload nginx
echo reloaded
