#!/bin/bash
echo "== uptime"; uptime
echo "== mem"; free -m
echo "== disk"; df -h / | tail -1
echo "== top cpu"; ps -eo pid,pcpu,pmem,rss,etime,comm,args --sort=-pcpu | head -8 | cut -c1-150
echo "== top mem"; ps -eo pid,pcpu,pmem,rss,comm --sort=-rss | head -6 | cut -c1-120
echo "== iowait/steal"; (command -v vmstat >/dev/null && vmstat 1 3 | tail -2) || true
echo "== conns"; ss -s | head -2
echo "== dir sizes"; du -xsh /var/log /var/cache /var/lib/docker /tmp /root /opt /var/www 2>/dev/null
echo "== swap"; swapon --show 2>/dev/null
