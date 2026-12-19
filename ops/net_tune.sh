#!/bin/bash
echo "before: $(sysctl -n net.ipv4.tcp_congestion_control) / $(sysctl -n net.core.default_qdisc)"
modprobe tcp_bbr 2>/dev/null
if grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control; then
  cat > /etc/sysctl.d/99-parley-net.conf <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
net.core.rmem_max = 8388608
net.core.wmem_max = 8388608
EOF
  echo tcp_bbr > /etc/modules-load.d/bbr.conf
  sysctl --system >/dev/null 2>&1
else
  echo "bbr not available in this kernel"
fi
echo "after: $(sysctl -n net.ipv4.tcp_congestion_control) / $(sysctl -n net.core.default_qdisc)"
echo "server-side speed test:"
curl -s -o /dev/null -w "  %{speed_download} B/s from cloudflare\n" --max-time 25 "https://speed.cloudflare.com/__down?bytes=40000000"
