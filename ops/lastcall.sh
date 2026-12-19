#!/bin/bash
echo "=== call service (invite/accept/end/ping app_state) ==="
journalctl -u parley-call --since "-8hour" --no-pager | grep -v "/health" | grep -iE "invite|accept|decline|/end|voip|apns|expire|lost|missed|state" | cut -c1-260 | tail -40
echo "=== livekit (aiai/sun) ==="
c=$(docker ps --format '{{.Names}}' 2>/dev/null | grep -i livekit | head -1)
if [ -z "$c" ]; then src="journalctl -u livekit --no-pager --since -8hour"; else src="docker logs --since 8h $c"; fi
$src 2>&1 | grep -v "twirp.go" | grep -E "starting RTC|participant active|mediaTrack|participant closing|room closed|subscri" | sed -E 's/"roomID.*"participant"/ p/; s/"participantID".*"reason"/ reason/' | cut -c1-230 | tail -40
