sleep 8
docker logs --tail 15 matrix-caddy-1 2>&1 | grep -i -E 'obtain|certificate|error|acme' | cut -c1-200 | tail -8
t() { curl -s -m 15 -o /dev/null -w "$1 -> %{http_code}\n" --resolve "$2:8448:127.0.0.1" "https://$2:8448$3" $4; }
t "im call health   " im.koifortune.top /call/v1/health
t "im push (GET 405)" im.koifortune.top /_matrix/push/v1/notify
t "im home          " im.koifortune.top /
t "im dl            " im.koifortune.top /dl/
t "im udid status   " im.koifortune.top /udid/status
t "im livekit jwt   " im.koifortune.top /livekit/jwt/healthz
t "im sfu           " im.koifortune.top /livekit/sfu/
t "chat portal      " chat.koifortune.top /
t "chat jwt         " chat.koifortune.top /livekit/jwt/healthz
t "matrix versions  " matrix.koifortune.top /_matrix/client/versions
curl -s -m 15 --resolve im.koifortune.top:8448:127.0.0.1 https://im.koifortune.top:8448/call/v1/health; echo
ls /opt/matrix/caddy-data/caddy/certificates/acme-v02.api.letsencrypt.org-directory/ 2>/dev/null
