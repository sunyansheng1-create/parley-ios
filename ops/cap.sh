#!/bin/bash
echo "cpus: $(nproc)"; free -m | sed -n 2p
for f in /opt/matrix/livekit.yaml /opt/livekit/livekit.yaml; do
  [ -f "$f" ] || continue
  echo "--- $f"
  grep -vE '^\s*[A-Za-z0-9_-]+:\s*[A-Za-z0-9+/=]{24,}\s*$' "$f"
done
ss -lunp | grep -E '7882|3478|5000' | head -5
ss -ltnp | grep -E '7880|7881|3478' | head -5
