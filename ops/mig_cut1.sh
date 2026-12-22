set -e
systemctl stop calljanitor proxy-portal parley-call parley-gateway parley-udid
sleep 2
cd /
tar czf /tmp/state.tgz opt/proxy-portal/data var/lib/parley-call var/lib/calljanitor var/www/im etc/parley-gateway
ls -la /tmp/state.tgz
scp -q -i /root/.ssh/mig_key -o StrictHostKeyChecking=no /tmp/state.tgz root@47.74.40.93:/tmp/state.tgz && echo SENT
