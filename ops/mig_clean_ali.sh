rm -rf /root/mig-stage /tmp/mig.tgz /tmp/state.tgz /tmp/mig_*.sh /tmp/ali_*.sh
grep -c 'tmp-mig' /root/.ssh/authorized_keys || true
for u in parley-gateway parley-call parley-udid proxy-portal calljanitor; do echo "--- $u: $(systemctl is-active $u)"; journalctl -u $u --no-pager -n 4 -o cat 2>/dev/null | cut -c1-160; done
echo "--- caddy errors"; docker logs --since 10m matrix-caddy-1 2>&1 | grep -i '"level":"error"' | cut -c1-200 | tail -5
ls -la /opt/matrix/caddy-data/caddy/certificates/acme-v02.api.letsencrypt.org-directory/im.koifortune.top/ | tail -3
free -m | sed -n 2,3p
