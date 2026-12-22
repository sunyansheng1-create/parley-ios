OLD=74.82.193.227; NEW=212.50.250.151
sed -i "s/$OLD/$NEW/g" /etc/coturn/turnserver.conf /etc/hosts /opt/proxy-portal/app.py
grep -n 'log-file' /etc/coturn/turnserver.conf
touch /var/log/coturn.log; chown turnserver:turnserver /var/log/coturn.log 2>/dev/null || chown coturn:coturn /var/log/coturn.log 2>/dev/null
systemctl restart coturn proxy-portal
sleep 3
systemctl is-active coturn proxy-portal
ss -H -tuln | grep -E ':3478|:5349|:5000'
grep -rn "$OLD" /etc /opt/parley-gateway /opt/livekit /opt/proxy-portal -s -I 2>/dev/null | grep -v -E 'known_hosts|\.bak|/backups' | cut -c1-120
