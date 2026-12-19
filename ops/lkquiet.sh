#!/bin/bash
# Quiet LiveKit's per-request API logging (call janitor polls ~1/s) - keep warnings only.
f=/opt/livekit/livekit.yaml
if grep -q '^logging:' $f; then
  echo "logging section already present:"; grep -A3 '^logging:' $f
else
  printf '\nlogging:\n  level: warn\n' >> $f
  cd /opt/livekit && docker compose up -d --force-recreate 2>&1 | tail -3
fi
docker ps --format '{{.Names}} {{.Status}}' | grep -i livekit
