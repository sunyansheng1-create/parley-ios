echo "== sizes"; du -sh /opt/parley-gateway /opt/proxy-portal /opt/calljanitor.py /var/www/im /opt/proxy-portal/downloads /opt/proxy-portal/data /etc/parley-gateway 2>/dev/null
ls -la /opt/parley-gateway | head -30
echo "== units"; for u in parley-gateway parley-call parley-udid calljanitor proxy-portal; do echo "--- $u"; systemctl cat $u | grep -v '^#' | grep -E 'ExecStart|WorkingDirectory|EnvironmentFile|Environment=|User=|ReadWritePaths'; done
echo "== python"; python3 --version; ls /opt/parley-gateway/venv/bin/python 2>/dev/null; which gunicorn
echo "== env files (names only)"; ls -la /etc/parley-gateway /opt/proxy-portal/*.env 2>/dev/null
echo "== pip freeze subset"; pip3 freeze 2>/dev/null | grep -i -E 'flask|gunicorn|httpx|h2|jwt|pyjwt|cryptography|requests|hyper|firebase|pywebpush|werkzeug|pillow|qrcode'
echo "== imports"; grep -h -E '^(import|from) ' /opt/parley-gateway/*.py /opt/proxy-portal/*.py /opt/calljanitor.py | sed 's/ as .*//' | awk '{print $2}' | cut -d. -f1 | sort -u | tr '\n' ' '
echo; echo "== state files"; ls /opt/parley-gateway/*.db /opt/parley-gateway/*.json /opt/parley-gateway/data 2>/dev/null; ls /opt/proxy-portal/data | head
echo "== certs / limits"; cat /etc/nginx/conf.d/00-parley-limits.conf; ls /var/www/im | head -20
echo "== livekit yaml"; grep -n -E 'keys|port|key' /opt/livekit/livekit.yaml | sed 's/: .*secret.*/: <hidden>/' | head
echo "== crontab"; crontab -l 2>/dev/null | grep -v '^#'
