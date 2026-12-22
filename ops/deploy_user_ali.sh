set -e
id parleydeploy >/dev/null 2>&1 || useradd -m -s /bin/bash parleydeploy
install -d -m 700 -o parleydeploy -g parleydeploy /home/parleydeploy/.ssh
install -m 600 -o parleydeploy -g parleydeploy /tmp/ak.txt /home/parleydeploy/.ssh/authorized_keys
rm -f /tmp/ak.txt
mkdir -p /var/www/im/dl
chown -R parleydeploy:parleydeploy /var/www/im/dl
passwd -l parleydeploy >/dev/null
ls -ld /var/www/im/dl
echo "HOSTKEY: 47.74.40.93 $(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)"
