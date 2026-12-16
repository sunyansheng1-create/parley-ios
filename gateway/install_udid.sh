#!/bin/bash
# Run on BWH as root. Expects /tmp/udid.env, /tmp/deploy.pub, /tmp/udid_service.py, /tmp/im.conf
set -e
id parleydeploy >/dev/null 2>&1 || useradd -m -s /bin/bash parleydeploy
mkdir -p /var/www/im/dl /var/www/im/udid /var/lib/parley-udid /home/parleydeploy/.ssh
chown parleydeploy:parleydeploy /var/www/im/dl
chmod 755 /var/www/im/dl
echo "restrict $(cat /tmp/deploy.pub)" > /home/parleydeploy/.ssh/authorized_keys
chown -R parleydeploy:parleydeploy /home/parleydeploy/.ssh
chmod 700 /home/parleydeploy/.ssh; chmod 600 /home/parleydeploy/.ssh/authorized_keys

install -m 600 /tmp/udid.env /etc/parley-gateway/udid.env
install -m 644 /tmp/udid_service.py /opt/parley-gateway/udid_service.py
cp /etc/nginx/conf.d/im.conf /etc/nginx/im.conf.bak-udid
install -m 644 /tmp/im.conf /etc/nginx/conf.d/im.conf

cat > /etc/systemd/system/parley-udid.service <<'EOF'
[Unit]
Description=Parley UDID self-service
After=network.target

[Service]
WorkingDirectory=/opt/parley-gateway
EnvironmentFile=/etc/parley-gateway/udid.env
ExecStart=/usr/local/bin/gunicorn --bind 127.0.0.1:5101 --workers 1 --threads 4 --timeout 30 udid_service:app
Restart=always

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable parley-udid >/dev/null 2>&1
systemctl restart parley-udid
nginx -t
systemctl reload nginx
sleep 1
systemctl is-active parley-udid
