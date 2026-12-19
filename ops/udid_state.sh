#!/bin/bash
python3 - <<'PY'
import json, time, hashlib
d = json.load(open('/var/lib/parley-udid/devices.json'))
try:
    b = set(json.load(open('/var/www/im/dl/built.json')).get('udid_hashes', []))
except Exception as e:
    b = set(); print('built.json err', e)
now = time.time()
for u, v in d.items():
    h = hashlib.sha256(u.upper().encode()).hexdigest()
    print(u[:8], v.get('product'), 'reg=', v.get('registered'), 'built=', h in b,
          'added_min_ago=', int((now - v.get('added', 0)) / 60), 'reg_at_min_ago=', int((now - v['registered_at']) / 60) if v.get('registered_at') else None)
PY
ls -la --time-style=full-iso /var/www/im/dl/
