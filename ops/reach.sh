#!/bin/bash
for u in https://api.push.apple.com https://api.sandbox.push.apple.com https://api.appstoreconnect.apple.com https://github.com; do
  printf '%s -> ' "$u"; curl -s -o /dev/null -m 8 -w '%{http_code} %{time_total}s\n' "$u" || echo fail
done
echo "ip: $(curl -s -m 5 https://ipinfo.io/ip) $(curl -s -m 5 https://ipinfo.io/country)"
echo "ports in use:"; ss -ltnH | awk '{print $4}' | grep -E ':(80|443|8448|8443|4443)$' | sort -u | tr '\n' ' '; echo
