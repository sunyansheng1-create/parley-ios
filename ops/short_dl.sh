set -e
cd /opt/matrix
cp Caddyfile Caddyfile.bak-shortdl
python3 - <<'PY'
s = open('/opt/matrix/Caddyfile').read()
i = s.index('chat.koifortune.top:8448 {')
j = s.index('\thandle {\n', i)
add = '''\t@apk path /apk /Parley.apk /parley.apk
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