echo "== os/cpu/mem/disk"; . /etc/os-release; echo $PRETTY_NAME; nproc; free -m | sed -n 2p; df -h / | tail -1
echo "== docker"; docker ps --format '{{.Names}}\t{{.Image}}\t{{.Status}}'
echo "== docker mem"; docker stats --no-stream --format '{{.Name}} cpu={{.CPUPerc}} mem={{.MemUsage}}'
echo "== listen"; ss -H -tuln | grep -v -E '127\.0\.0|\[::1\]' | awk '{print $1, $5}' | sort -u
echo "== systemd"; systemctl list-units --type=service --state=running --no-legend | awk '{print $1}' | grep -v -E 'getty|systemd|dbus|cron|rsyslog|polkit|unattended|multipathd|networkd|resolved|udisks|qemu|snapd|irqbalance|ModemManager|packagekit|aliyun|AliYun'
echo "== python/pip"; python3 --version; pip3 --version 2>&1 | head -1
echo "== /opt"; ls /opt /opt/matrix
echo "== caddy"; grep -n -E '^\S.*\{|handle|reverse_proxy' /opt/matrix/Caddyfile | head -40
