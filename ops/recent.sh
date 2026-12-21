#!/bin/bash
echo "== non-200 call/matrix since 10:57"
awk '{print}' /var/log/nginx/access.log | grep -E '21/Dec/2026:1[01]:' | grep -E '" (4|5)[0-9][0-9] ' | grep -v lounge | cut -c1-200 | tail -n 15
echo "== journal errors"
journalctl -u parley-call -u parley-gateway --since '2026-12-21 10:50' --no-pager | grep -iE 'error|warn|Traceback|exception' | tail -n 15
echo "== other users of 443 / proxies"
ss -tn state established '( sport = :443 )' | wc -l
echo "== load"
uptime
echo "== android clients last 10 min by IP-less UA"
grep -E '21/Dec/2026:11:(3|4)' /var/log/nginx/access.log | grep -v lounge | awk -F'"' '{print $6}' | sort | uniq -c | sort -rn | head
