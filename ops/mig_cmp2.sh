A=$(grep mxkey /opt/livekit/livekit.yaml | head -1 | sed 's/.*mxkey: *//')
printf '%s' "$A" | sha256sum | cut -c1-10
