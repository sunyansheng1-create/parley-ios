#!/bin/bash
echo "== date"; date
echo "== iptables INPUT"; iptables -S 2>&1 | head -40
echo "== nft"; nft list ruleset 2>&1 | head -60
echo "== ufw/fail2ban"; (ufw status 2>&1 | head -5); (systemctl is-active fail2ban 2>&1); (fail2ban-client status 2>&1 | head -10)
echo "== listeners"; ss -ltnup | grep -E ':(80|443|8443|5100|5101|5102|3478|5349|7880|7881|7882) ' | cut -c1-140
echo "== stream conf"; nginx -T 2>/dev/null | sed -n '/^stream/,/^}/p' | head -60
echo "== conntrack / syn"; ss -s | head -5
echo "== recent kernel drops"; dmesg -T 2>/dev/null | tail -n 8
echo "== nginx error tail"; tail -n 8 /var/log/nginx/error.log | cut -c1-200
echo "== TLS local test"; curl -sk -m5 --resolve im.koifortune.top:443:127.0.0.1 -o /dev/null -w 'local443=%{http_code}\n' https://im.koifortune.top/call/v1/health
echo "== cert"; echo | openssl s_client -connect 127.0.0.1:443 -servername im.koifortune.top 2>/dev/null | openssl x509 -noout -dates -subject 2>&1
echo "== recent changes to /etc"; find /etc -newermt '2026-12-21 08:00' -type f 2>/dev/null | head -20
echo "== who ssh'd today"; last -n 8 | head -8
