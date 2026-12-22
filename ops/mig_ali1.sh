set -e
# remove temp key from authorized_keys
sed -i '/ tmp-mig$/d' /root/.ssh/authorized_keys
apt-get install -y python3-venv >/dev/null 2>&1 || (apt-get update -qq && apt-get install -y python3-venv >/dev/null)
mkdir -p /root/mig-stage && tar xzf /tmp/mig.tgz -C /root/mig-stage
cd /root/mig-stage
# code + env + static into final places (services not started yet)
mkdir -p /opt /etc /var/www /var/lib
cp -a opt/parley-gateway opt/proxy-portal opt/calljanitor.py /opt/
cp -a etc/parley-gateway /etc/ ; cp -a etc/calljanitor.env /etc/
cp -a var/www/im /var/www/
cp -a var/lib/parley-call var/lib/calljanitor /var/lib/
python3 -m venv /opt/pyvenv
/opt/pyvenv/bin/pip install -q --upgrade pip
/opt/pyvenv/bin/pip install -q flask gunicorn "httpx[http2]" h2 pyjwt cryptography pillow pywebpush qrcode requests
/opt/pyvenv/bin/python -c "import flask,httpx,jwt,cryptography,PIL,pywebpush,qrcode,requests;print('deps ok')"
echo "--- env var NAMES only"
for f in /etc/parley-gateway/*.env /etc/calljanitor.env; do echo "$f: $(sed 's/=.*//' $f | tr '\n' ' ')"; done
echo "--- unit files (secrets masked)"
for u in parley-gateway parley-call parley-udid calljanitor proxy-portal; do echo "##### $u"; sed -E 's/(SECRET|PASS|HASH|KEY)([A-Z_]*)=.*/\1\2=<masked>/' etc/systemd/system/$u.service; done
df -h / | tail -1; free -m | sed -n 2p
