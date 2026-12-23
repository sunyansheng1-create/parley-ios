cd /opt/matrix
cp Caddyfile Caddyfile.bak-acclog
python3 - <<'PY'
import re
p='/opt/matrix/Caddyfile'
s=open(p).read()
# only the matrix and im sites: access logs at INFO (default) so we can see device traffic
for host in ('matrix.koifortune.top:8448','im.koifortune.top:8448'):
    i=s.index(host+' {')
    j=s.index('level ERROR',i)
    if j-i<200:
        s=s[:j]+'level INFO'+s[j+len('level ERROR'):]
open(p,'w').write(s)
PY
docker exec matrix-caddy-1 caddy reload --config /etc/caddy/Caddyfile 2>&1 | tail -2
sleep 2
docker logs --since 20s matrix-caddy-1 2>&1 | grep -c 'handled request'
