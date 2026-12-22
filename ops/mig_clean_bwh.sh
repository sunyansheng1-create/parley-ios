systemctl disable --now parley-gateway parley-call parley-udid calljanitor proxy-portal 2>&1 | grep -v Removed
docker stop livekit-livekit-1 livekit-jwt-1 >/dev/null 2>&1; docker update --restart=no livekit-livekit-1 livekit-jwt-1 >/dev/null 2>&1
rm -f /root/.ssh/mig_key /root/.ssh/mig_key.pub /tmp/mig.tgz /tmp/state.tgz /tmp/mig_*.sh /tmp/bwh_*.sh
echo "BWH still running:"; systemctl is-active nginx xray coturn
docker ps --format '{{.Names}}' | tr '\n' ' '; echo
