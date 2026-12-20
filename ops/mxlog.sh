#!/bin/bash
docker ps --format '{{.Names}}'
for c in $(docker ps --format '{{.Names}}' | grep -iE 'tuwunel|homeserver|synapse|conduit'); do
  echo "=== $c"
  docker logs --since 45m $c 2>&1 | grep -iE "login|register|forbidden|denied|invalid|M_[A-Z_]+" | cut -c1-260 | tail -25
done
echo "=== caddy login/register requests"
docker logs --since 45m matrix-caddy-1 2>&1 | grep -E '_matrix/client/v3/(login|register)' | sed -E 's/.*"method": ?"([A-Z]+)".*"uri": ?"([^"]+)".*/\1 \2/' | tail -15
docker logs --since 45m matrix-caddy-1 2>&1 | grep -E '_matrix/client/v3/(login|register)' | grep -oE '"status": ?[0-9]+' | sort | uniq -c
docker logs --since 45m matrix-caddy-1 2>&1 | grep -E '_matrix/client/v3/(login|register)' | tail -3 | cut -c1-900
