echo "== listening =="; ss -tulnpH | awk '{print $1,$5,$7}' | sort -u
echo "== systemd running =="; systemctl list-units --type=service --state=running --no-legend | awk '{print $1}' | grep -v -E 'getty|systemd|dbus|cron|rsyslog|ssh|polkit|unattended|multipathd|networkd|resolved|udisks|qemu|snapd|irqbalance|ModemManager|packagekit'
echo "== docker =="; docker ps --format '{{.Names}}\t{{.Image}}\t{{.Ports}}' 2>/dev/null
echo "== nginx stream/http =="; ls /etc/nginx/conf.d /etc/nginx/sites-enabled 2>/dev/null; grep -rhE 'listen|server_name|proxy_pass|^stream|map ' /etc/nginx/nginx.conf /etc/nginx/conf.d /etc/nginx/sites-enabled 2>/dev/null | sort -u | head -40
echo "== opt =="; ls /opt
echo "== disk/mem =="; df -h / | tail -1; free -m | sed -n 2p
