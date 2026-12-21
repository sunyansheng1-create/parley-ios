#!/bin/bash
# Aliyun only exposes 22/443 to the internet. Carry LiveKit ICE-TCP over 443: non-TLS (no SNI) traffic goes to LiveKit.
set -e
cd /opt/matrix
cp docker-compose.yml docker-compose.yml.bak-ice443
cp livekit.yaml livekit.yaml.bak-ice443
cp sni-nginx.conf sni-nginx.conf.bak-ice443
python3 - <<'PY'
import re
c = open("/opt/matrix/docker-compose.yml").read()
c = c.replace('      - "7881:7881/tcp"\n', '      - "127.0.0.1:7443:443/tcp"\n')
open("/opt/matrix/docker-compose.yml", "w").write(c)
y = open("/opt/matrix/livekit.yaml").read()
y = re.sub(r"tcp_port:\s*\d+", "tcp_port: 443", y)
open("/opt/matrix/livekit.yaml", "w").write(y)
n = open("/opt/matrix/sni-nginx.conf").read()
if '"" 127.0.0.1:7443' not in n:
    n = n.replace("    default 127.0.0.1:4443;\n", '    "" 127.0.0.1:7443;\n    default 127.0.0.1:4443;\n')
open("/opt/matrix/sni-nginx.conf", "w").write(n)
PY
docker run --rm -v /opt/matrix/sni-nginx.conf:/etc/nginx/nginx.conf:ro nginx:alpine nginx -t 2>&1 | tail -2
docker compose up -d livekit
docker compose restart sni
sleep 4
docker ps --format '{{.Names}} {{.Status}} {{.Ports}}' | grep -E 'livekit|sni'
ss -ltn | grep -E ':7443'
docker logs matrix-livekit-1 2>&1 | tail -3 | cut -c1-260
