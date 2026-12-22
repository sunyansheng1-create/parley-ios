set -e
cd /opt/matrix
cp Caddyfile Caddyfile.bak-apk2
python3 - <<'PY'
s = open('/opt/matrix/Caddyfile').read()
i = s.index('im.koifortune.top:8448 {')
j = s.index('\thandle /dl/* {', i)
add = '''\t@apk path /apk /Parley.apk /android/Parley.apk /android/apk /dl/parley.apk
\thandle @apk {
\t\troot * /srv/im
\t\trewrite * /dl/Parley.apk
\t\theader Cache-Control "no-store"
\t\theader Content-Disposition "attachment; filename=Parley.apk"
\t\tfile_server
\t}
'''
open('/opt/matrix/Caddyfile','w').write(s[:j] + add + s[j:])
PY
docker compose exec -T caddy caddy validate --config /etc/caddy/Caddyfile
docker compose exec -T caddy caddy reload --config /etc/caddy/Caddyfile
sleep 2
for u in /apk /parley.apk /android/Parley.apk /dl/parley.apk /android/; do echo $u $(curl -s -o /dev/null -w '%{http_code} %{size_download}' -r 0-99 https://im.koifortune.top$u); done
