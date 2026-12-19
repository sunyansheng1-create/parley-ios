#!/bin/bash
# BWH (push gateway / call service / nginx) hardening. Idempotent.
set -e

# 1. systemd sandboxing + restart policy for both Python services
for svc in parley-gateway parley-call; do
  mkdir -p /etc/systemd/system/$svc.service.d
  rw=""
  [ "$svc" = parley-call ] && rw="ReadWritePaths=/var/lib/parley-call"
  cat > /etc/systemd/system/$svc.service.d/harden.conf <<EOF
[Service]
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
ProtectKernelTunables=true
ProtectControlGroups=true
RestrictSUIDSGID=true
LockPersonality=true
MemoryMax=300M
Restart=always
RestartSec=2
StartLimitIntervalSec=0
$rw
EOF
done
# 2. gunicorn: recycle workers periodically (memory creep), graceful shutdown
for f in /etc/systemd/system/parley-gateway.service /etc/systemd/system/parley-call.service; do
  grep -q -- '--max-requests' $f || sed -i 's#^ExecStart=\(/usr/local/bin/gunicorn \)#ExecStart=\1--max-requests 5000 --max-requests-jitter 500 --graceful-timeout 10 #' $f
done
systemctl daemon-reload

# 3. nginx (all clients arrive via the SNI stream proxy as 127.0.0.1, so these are global flood guards): rate limits on public endpoints, gzip, stricter headers
cat > /etc/nginx/conf.d/00-parley-limits.conf <<'EOF'
limit_req_zone $binary_remote_addr zone=parley_call:10m rate=60r/s;
limit_req_zone $binary_remote_addr zone=parley_push:10m rate=60r/s;
limit_req_zone $binary_remote_addr zone=parley_udid:10m rate=5r/s;
limit_req_status 429;
gzip on;
gzip_types text/css application/javascript application/json text/plain text/xml;
gzip_min_length 512;
EOF
python3 - <<'PY'
p = '/etc/nginx/conf.d/im.conf'
s = open(p).read()
if 'parley_call' not in s:
    s = s.replace('location /_matrix/push/ {', 'location /_matrix/push/ {\n        limit_req zone=parley_push burst=200 nodelay;')
    s = s.replace('location ~ ^/udid/(enroll|callback|status|api/) {', 'location ~ ^/udid/(enroll|callback|status|api/) {\n        limit_req zone=parley_udid burst=30 nodelay;')
    s = s.replace('location /call/ {', 'location /call/ {\n        limit_req zone=parley_call burst=200 nodelay;')
    s = s.replace('add_header X-Content-Type-Options nosniff always;\n',
                  'add_header X-Content-Type-Options nosniff always;\n    add_header X-Frame-Options DENY always;\n    add_header Referrer-Policy no-referrer always;\n', 1)
    open(p, 'w').write(s)
PY
nginx -t
systemctl reload nginx

# 4. journald cap
mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=200M\nMaxRetentionSec=14day\n' > /etc/systemd/journald.conf.d/parley.conf
systemctl restart systemd-journald

# 5. brute-force protection on SSH (AlmaLinux: yum + nftables)
if ! command -v fail2ban-client >/dev/null; then
  yum install -y epel-release >/dev/null 2>&1 || true
  yum install -y fail2ban >/dev/null 2>&1 || true
fi
if command -v fail2ban-client >/dev/null; then
  printf '[sshd]\nenabled = true\nbackend = systemd\nbanaction = nftables\nbanaction_allports = nftables[type=allports]\nmaxretry = 5\nfindtime = 10m\nbantime = 1h\n' > /etc/fail2ban/jail.d/parley.local
  systemctl enable --now fail2ban >/dev/null 2>&1 || true
  systemctl restart fail2ban || true
fi

# 6. nightly backup of service state + configs (7 days)
mkdir -p /opt/backups
cat > /usr/local/bin/parley-backup.sh <<'EOS'
#!/bin/bash
f=/opt/backups/bwh-$(date +%F).tgz
tar czf "$f" /var/lib/parley-call /var/lib/parley-udid /etc/parley-gateway /opt/parley-gateway/*.py /etc/nginx/conf.d /etc/systemd/system/parley-*.service /etc/systemd/system/parley-*.service.d /var/www/im 2>/dev/null
chmod 600 "$f"
ls -1t /opt/backups/bwh-*.tgz | tail -n +8 | xargs -r rm -f
EOS
chmod +x /usr/local/bin/parley-backup.sh
echo '30 20 * * * root /usr/local/bin/parley-backup.sh' > /etc/cron.d/parley-backup

# 7. watchdog: every minute make sure the three local services answer; restart whichever does not
cat > /usr/local/bin/parley-watchdog.sh <<'EOS'
#!/bin/bash
chk() { curl -fsS -m 4 -o /dev/null "$2" || { logger -t parley-watchdog "$1 unhealthy, restarting"; systemctl restart "$1"; }; }
chk parley-gateway http://127.0.0.1:5100/_matrix/push/v1/health
chk parley-call http://127.0.0.1:5102/v1/health
EOS
chmod +x /usr/local/bin/parley-watchdog.sh
echo '* * * * * root /usr/local/bin/parley-watchdog.sh' > /etc/cron.d/parley-watchdog

echo done
