set -e
cd /
rm -f /tmp/mig.tgz
FILES="opt/parley-gateway opt/calljanitor.py opt/proxy-portal etc/parley-gateway etc/calljanitor.env var/www/im var/lib/parley-call var/lib/calljanitor
etc/systemd/system/parley-gateway.service etc/systemd/system/parley-call.service etc/systemd/system/parley-udid.service etc/systemd/system/calljanitor.service etc/systemd/system/proxy-portal.service"
EX=""
for f in $FILES; do [ -e "$f" ] && EX="$EX $f" || echo "missing $f"; done
tar czf /tmp/mig.tgz --exclude='__pycache__' --exclude='*.bak' --exclude='*.bak2' --exclude='*.bak-lounge' $EX
ls -la /tmp/mig.tgz
