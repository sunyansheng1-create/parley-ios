set -e
sed -i '/ tmp-mig$/d' /root/.ssh/authorized_keys
systemctl stop proxy-portal parley-call parley-gateway parley-udid
tar xzf /tmp/state.tgz -C /
chown -R root:root /var/lib/parley-call /var/lib/calljanitor 2>/dev/null || true
systemctl start parley-gateway parley-udid proxy-portal parley-call calljanitor
sleep 3
systemctl is-active parley-gateway parley-call parley-udid proxy-portal calljanitor
# flip the SNI relay: im/chat now terminate on this box (Caddy)
cd /opt/matrix
cp sni-nginx.conf sni-nginx.conf.bak-pre-cutover
sed -i 's#^\(\s*im.koifortune.top\) .*#\1 127.0.0.1:8448;#; s#^\(\s*chat.koifortune.top\) .*#\1 127.0.0.1:8448;#' sni-nginx.conf
grep -n -E 'im\.|chat\.|matrix\.' sni-nginx.conf
docker exec matrix-sni-1 nginx -t 2>&1 | tail -1
docker restart matrix-sni-1 >/dev/null
sleep 2
docker ps --format '{{.Names}} {{.Status}}' | grep sni
