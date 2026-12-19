#!/bin/bash
chmod 644 /var/www/im/udid/*.html
systemctl restart parley-udid
sleep 2
systemctl is-active parley-udid
U=$(python3 -c 'import json; d=json.load(open("/var/lib/parley-udid/devices.json")); print(list(d)[0])')
echo "udid ${U:0:8}"
curl -s "https://im.koifortune.top/udid/status?u=$U"
for p in install done; do curl -s -o /dev/null -w "%{http_code} " https://im.koifortune.top/udid/$p.html; done
echo
