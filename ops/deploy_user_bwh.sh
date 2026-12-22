id parleydeploy
echo "--- authorized_keys (key body truncated)"; sed -E 's/(ssh-[a-z0-9]+ [A-Za-z0-9+\/]{20})[A-Za-z0-9+\/=]*/\1…/' /home/parleydeploy/.ssh/authorized_keys
echo "--- dl perms"; ls -ld /var/www/im /var/www/im/dl; ls -la /var/www/im/dl | head
grep -n -i -A6 'parleydeploy' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/* 2>/dev/null | head -20
