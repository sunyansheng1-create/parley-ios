#!/bin/bash
# Run on BWH as root. Idempotent. Expects /tmp/call_service.py and /tmp/im.conf
# APNs key/team ids are taken from the existing parley-gateway unit; LiveKit secret is read
# from /opt/livekit/livekit.yaml at runtime (never copied).
set -e
mkdir -p /var/lib/parley-call
install -m 644 /tmp/call_service.py /opt/parley-gateway/call_service.py

# LiveKit: create rooms on first join
if grep -q 'auto_create: false' /opt/livekit/livekit.yaml; then
  sed -i 's/auto_create: false/auto_create: true/' /opt/livekit/livekit.yaml
  (cd /opt/livekit && docker compose up -d --force-recreate livekit)
fi

# nginx (only touch when different)
if ! cmp -s /tmp/im.conf /etc/nginx/conf.d/im.conf; then
  cp /etc/nginx/conf.d/im.conf /etc/nginx/im.conf.bak-call
  install -m 644 /tmp/im.conf /etc/nginx/conf.d/im.conf
fi

KID=$(systemctl show parley-gateway -p Environment --value | tr ' ' '\n' | sed -n 's/^APNS_KEY_ID=//p')
TID=$(systemctl show parley-gateway -p Environment --value | tr ' ' '\n' | sed -n 's/^APNS_TEAM_ID=//p')
cat > /etc/systemd/system/parley-call.service <<EOF
[Unit]
Description=Parley call service (signalling + VoIP push + LiveKit tokens)
After=network.target

[Service]
WorkingDirectory=/opt/parley-gateway
Environment=APNS_KEY_ID=$KID
Environment=APNS_TEAM_ID=$TID
Environment=APNS_KEY_PATH=/etc/parley-gateway/AuthKey.p8
Environment=VOIP_TOPIC=com.hkkaifu.parley.voip
Environment=LIVEKIT_YAML=/opt/livekit/livekit.yaml
EnvironmentFile=-/etc/parley-gateway/bridge.env
ExecStart=/usr/local/bin/gunicorn --bind 127.0.0.1:5102 --workers 1 --threads 8 --timeout 30 call_service:app
Restart=always

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable parley-call >/dev/null 2>&1
systemctl restart parley-call
nginx -t
systemctl reload nginx
sleep 2
systemctl is-active parley-call
curl -s http://127.0.0.1:5102/v1/health; echo
