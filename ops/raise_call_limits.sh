#!/bin/bash
# A call heartbeats every 2 s from each side (~1 req/s per call). Keep the flood guard well above real load.
set -e
sed -i 's/zone=parley_call:10m rate=60r\/s/zone=parley_call:10m rate=400r\/s/' /etc/nginx/conf.d/00-parley-limits.conf
sed -i 's/zone=parley_call burst=200 nodelay/zone=parley_call burst=800 nodelay/' /etc/nginx/conf.d/im.conf
sed -i 's/--threads 8/--threads 16/' /etc/systemd/system/parley-call.service
nginx -t
systemctl reload nginx
systemctl daemon-reload
# (parley-call keeps its in-memory calls, so the new thread count applies at its next restart)
grep -h parley_call /etc/nginx/conf.d/*.conf
