journalctl -u parley-call --since '-60min' --no-pager | grep -E 'invite|accepted|ended|device registered|element' | tail -n 25
echo ---
ls /var/log/nginx/ | head
echo --- pending per minute
grep '/call/v1/pending' /var/log/nginx/access.log | awk '{print substr($4,2,17)}' | sort | uniq -c | tail -n 45
