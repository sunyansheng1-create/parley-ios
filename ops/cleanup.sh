#!/bin/bash
# Safe housekeeping: package caches, old journal, stray temp files. Never touches service data.
before=$(df -m / | awk 'NR==2{print $3}')
journalctl --vacuum-size=150M >/dev/null 2>&1
if command -v dnf >/dev/null; then dnf clean all >/dev/null 2>&1; rm -rf /var/cache/dnf/* 2>/dev/null; fi
if command -v apt-get >/dev/null; then apt-get clean >/dev/null 2>&1; fi
find /var/log -type f \( -name '*.gz' -o -name '*.[0-9]' -o -name '*.old' \) -mtime +7 -delete 2>/dev/null
find /tmp -maxdepth 1 -type f \( -name '*.sh' -o -name 'h.body' -o -name 'login.json' \) -mtime +2 -delete 2>/dev/null
rm -rf /tmp/usr 2>/dev/null
if command -v docker >/dev/null; then docker image prune -f >/dev/null 2>&1; docker builder prune -f >/dev/null 2>&1; fi
sync
after=$(df -m / | awk 'NR==2{print $3}')
echo "freed $((before-after)) MB; now: $(df -h / | awk 'NR==2{print $3 " used, " $5}')"
