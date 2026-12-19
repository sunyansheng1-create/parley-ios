#!/bin/bash
# Aliyun (Matrix host) hardening: docker log rotation, quieter Caddy, journald cap, nightly consistent backup.
set -e
cd /opt/matrix
ts=$(date +%s)
cp docker-compose.yml docker-compose.yml.bak-$ts
cp Caddyfile Caddyfile.bak-$ts
python3 - <<'PY'
s = open('docker-compose.yml').read()
if 'x-logging' not in s:
    s = 'x-logging: &logging\n  driver: json-file\n  options:\n    max-size: "10m"\n    max-file: "3"\n\n' + s
    s = s.replace('    restart: unless-stopped\n', '    restart: unless-stopped\n    logging: *logging\n')
    open('docker-compose.yml', 'w').write(s)
c = open('Caddyfile').read()
if 'level ERROR' not in c:
    c = c.replace('output stdout\n\t\tformat console', 'output stdout\n\t\tformat console\n\t\tlevel ERROR')
    open('Caddyfile', 'w').write(c)
PY
docker compose config -q
big=$(docker inspect -f '{{.LogPath}}' matrix-caddy-1)
truncate -s 0 "$big"
docker compose up -d
# journald: cap at 300 MB / 14 days
mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=300M\nMaxRetentionSec=14day\n' > /etc/systemd/journald.conf.d/parley.conf
systemctl restart systemd-journald
journalctl --vacuum-size=300M >/dev/null 2>&1 || true
# nightly backup (04:00 China time = 20:00 UTC): stop Tuwunel for ~10 s so RocksDB is copied consistently
mkdir -p /opt/backups
cat > /opt/matrix/backup.sh <<'EOS'
#!/bin/bash
cd /opt/matrix || exit 1
f=/opt/backups/matrix-$(date +%F).tgz
docker compose stop tuwunel >/dev/null 2>&1
tar czf "$f" data tuwunel.toml docker-compose.yml Caddyfile element-config.json livekit.yaml sni-nginx.conf
docker compose start tuwunel >/dev/null 2>&1
chmod 600 "$f"
ls -1t /opt/backups/matrix-*.tgz | tail -n +8 | xargs -r rm -f
EOS
chmod +x /opt/matrix/backup.sh
echo '0 20 * * * root /opt/matrix/backup.sh >>/var/log/matrix-backup.log 2>&1' > /etc/cron.d/matrix-backup
docker image prune -f >/dev/null
df -h / | tail -1
docker ps --format '{{.Names}} {{.Status}}'
