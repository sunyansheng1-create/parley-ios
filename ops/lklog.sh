#!/bin/bash
c=$(docker ps --format '{{.Names}}' 2>/dev/null | grep -i livekit | head -1)
if [ -z "$c" ]; then
  src="journalctl -u livekit --no-pager --since -40min"
else
  src="docker logs --since 40m $c"
fi
$src 2>&1 | grep -v "twirp.go" | grep -iE "participant|track|publish|subscri|close|ice|connect" | cut -c1-330 | tail -45
