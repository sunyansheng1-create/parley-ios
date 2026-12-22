set -e
sed -i '/ tmp-mig$/d' /root/.ssh/authorized_keys
S=/root/mig-stage/etc/systemd/system
cd /opt/matrix
ts=$(date +%s)
cp docker-compose.yml docker-compose.yml.bak-mig-$ts
cp Caddyfile Caddyfile.bak-mig-$ts

echo "== ufw: allow docker subnet -> host service ports"
ufw allow from 172.19.0.0/16 to any port 5000:5102 proto tcp >/dev/null

echo "== patch compose"
python3 - <<'PY'
p='/opt/matrix/docker-compose.yml'
s=open(p).read()
if '127.0.0.1:7880:7880' not in s:
    s=s.replace('      - "7882:7882/udp"\n','      - "7882:7882/udp"\n      - "127.0.0.1:7880:7880/tcp"\n',1)
if '127.0.0.1:8081:8080' not in s:
    s=s.replace('    extra_hosts:\n      - "matrix.koifortune.top:host-gateway"\n','    ports:\n      - "127.0.0.1:8081:8080"\n    extra_hosts:\n      - "matrix.koifortune.top:host-gateway"\n',1)
if '/var/www/im:/srv/im:ro' not in s:
    s=s.replace('      - ./caddy-config:/config\n','      - ./caddy-config:/config\n      - /var/www/im:/srv/im:ro\n',1)
open(p,'w').write(s)
PY

echo "== caddy sites"
if ! grep -q '^im.koifortune.top:8448' Caddyfile; then
cat >> Caddyfile <<'EOF'

im.koifortune.top:8448 {
	log {
		output stdout
		format console
		level ERROR
	}
	encode zstd gzip
	header {
		Strict-Transport-Security "max-age=31536000"
		X-Content-Type-Options "nosniff"
		X-Frame-Options "DENY"
		Referrer-Policy "no-referrer"
	}
	handle /_matrix/push/* {
		reverse_proxy 172.19.0.1:5100
	}
	@udid path_regexp udid ^/udid/(enroll|callback|status|api/)
	handle @udid {
		reverse_proxy 172.19.0.1:5101
	}
	handle_path /call/* {
		reverse_proxy 172.19.0.1:5102
	}
	handle_path /livekit/jwt/* {
		reverse_proxy jwt:8080
	}
	handle_path /livekit/sfu/* {
		reverse_proxy livekit:7880
	}
	handle /dl/* {
		root * /srv/im
		header Cache-Control "no-store"
		@plist path *.plist
		header @plist Content-Type "text/xml"
		@ipa path *.ipa
		header @ipa Content-Type "application/octet-stream"
		file_server
	}
	handle {
		root * /srv/im
		try_files {path} {path}.html {path}/index.html
		file_server
	}
}

chat.koifortune.top:8448 {
	log {
		output stdout
		format console
		level ERROR
	}
	encode zstd gzip
	header {
		Strict-Transport-Security "max-age=31536000"
		X-Content-Type-Options "nosniff"
		X-Frame-Options "DENY"
		Referrer-Policy "no-referrer"
	}
	handle /_matrix/push/* {
		reverse_proxy 172.19.0.1:5100
	}
	handle_path /livekit/jwt/* {
		reverse_proxy jwt:8080
	}
	handle_path /livekit/sfu/* {
		reverse_proxy livekit:7880
	}
	handle {
		reverse_proxy 172.19.0.1:5000 {
			header_up X-Real-IP {remote_host}
			header_up X-Forwarded-Proto https
		}
	}
}
EOF
fi

echo "== systemd units"
for u in parley-gateway parley-call parley-udid calljanitor proxy-portal; do cp $S/$u.service /etc/systemd/system/$u.service; done
sed -i 's#/usr/local/bin/gunicorn#/opt/pyvenv/bin/gunicorn#; s#--bind 127.0.0.1:#--bind 172.19.0.1:#; s#^After=network.target#After=network.target docker.service#' /etc/systemd/system/parley-gateway.service /etc/systemd/system/parley-call.service /etc/systemd/system/parley-udid.service /etc/systemd/system/proxy-portal.service
sed -i 's#LIVEKIT_YAML=/opt/livekit/livekit.yaml#LIVEKIT_YAML=/opt/matrix/livekit.yaml#' /etc/systemd/system/parley-call.service
sed -i 's#/usr/bin/python3 /opt/calljanitor.py#/opt/pyvenv/bin/python /opt/calljanitor.py#' /etc/systemd/system/calljanitor.service
# udid signs the enrolment profile with the im.* cert: use Caddy's (auto-renewed) copy
sed -i '/^\[Service\]/a Environment=SIGN_CERT=/opt/matrix/caddy-data/caddy/certificates/acme-v02.api.letsencrypt.org-directory/im.koifortune.top/im.koifortune.top.crt\nEnvironment=SIGN_KEY=/opt/matrix/caddy-data/caddy/certificates/acme-v02.api.letsencrypt.org-directory/im.koifortune.top/im.koifortune.top.key' /etc/systemd/system/parley-udid.service
for u in parley-gateway parley-call; do
  mkdir -p /etc/systemd/system/$u.service.d
  cat > /etc/systemd/system/$u.service.d/harden.conf <<'EOF'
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
EOF
done
echo "ReadWritePaths=/var/lib/parley-call" >> /etc/systemd/system/parley-call.service.d/harden.conf
mkdir -p /etc/systemd/system/proxy-portal.service.d
cp /tmp/turn.conf /etc/systemd/system/proxy-portal.service.d/turn.conf
sed -i 's#turn:chat.koifortune.top:3478#turn:dc-nrt.koifortune.top:3478#' /etc/systemd/system/proxy-portal.service.d/turn.conf
rm -f /tmp/turn.conf

echo "== janitor: use the Aliyun LiveKit key"
SEC=$(grep -E '^\s*mxkey:' /opt/matrix/livekit.yaml | head -1 | sed 's/.*mxkey: *//')
sed -i '/^LK_KEY=/d;/^LK_SECRET=/d' /etc/calljanitor.env
printf 'LK_KEY=mxkey\nLK_SECRET=%s\n' "$SEC" >> /etc/calljanitor.env

echo "== recreate containers + start services (janitor stays OFF until cutover)"
cd /opt/matrix
docker compose up -d livekit jwt caddy 2>&1 | tail -5
systemctl daemon-reload
systemctl enable parley-gateway parley-call parley-udid proxy-portal calljanitor >/dev/null 2>&1
systemctl restart parley-gateway parley-udid proxy-portal parley-call
sleep 4
systemctl is-active parley-gateway parley-call parley-udid proxy-portal
ss -H -tln | grep -E ':(5000|5100|5101|5102|7880|8081) '
free -m | sed -n 2p
