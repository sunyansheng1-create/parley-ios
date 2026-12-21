#!/bin/bash
# Run on Aliyun (47.74.40.93). Relays im./chat.koifortune.top TLS (SNI passthrough) to BWH, and lets LiveKit auto-create rooms.
set -e
cd /opt/matrix
cp sni-nginx.conf sni-nginx.conf.bak-relay
cp livekit.yaml livekit.yaml.bak-relay
python3 - <<'PY'
p = "/opt/matrix/sni-nginx.conf"
s = open(p).read()
if "im.koifortune.top" not in s:
    s = s.replace("    matrix.koifortune.top 127.0.0.1:8448;\n",
                  "    matrix.koifortune.top 127.0.0.1:8448;\n"
                  "    im.koifortune.top 74.82.193.227:443;\n"
                  "    chat.koifortune.top 74.82.193.227:443;\n")
    s = s.replace("proxy_connect_timeout 5s;", "proxy_connect_timeout 5s;\n    proxy_timeout 86400s;")
    open(p, "w").write(s)
q = "/opt/matrix/livekit.yaml"
t = open(q).read().replace("auto_create: false", "auto_create: true")
open(q, "w").write(t)
PY
docker run --rm -v /opt/matrix/sni-nginx.conf:/etc/nginx/nginx.conf:ro nginx:alpine nginx -t
docker compose restart sni livekit
sleep 3
docker ps --format '{{.Names}} {{.Status}}' | grep -E 'sni|livekit'
echo "--- relay test (SNI im via local 443)"
curl -s -m8 --resolve im.koifortune.top:443:127.0.0.1 https://im.koifortune.top/call/v1/health; echo
echo "--- matrix still ok"
curl -s -m8 -o /dev/null -w '%{http_code}\n' --resolve matrix.koifortune.top:443:127.0.0.1 https://matrix.koifortune.top/_matrix/client/versions
