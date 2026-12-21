#!/bin/bash
for i in 1 2 3; do
  echo "== t$i $(date +%T)"
  ss -tin state established '( sport = :443 )' | head -12
  sleep 4
done
echo "== backend conns from nginx to 8443 / 4443"
ss -tn state established '( dport = :8443 or dport = :4443 )' | wc -l
echo "== dns authoritative"
dig +short NS koifortune.top 2>/dev/null | head
dig +short im.koifortune.top 2>/dev/null
dig +short AAAA im.koifortune.top 2>/dev/null
