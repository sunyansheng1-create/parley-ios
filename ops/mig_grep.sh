cd /opt
echo "--- janitor/gateway"
grep -n -E '127\.0\.0\.1|localhost|koifortune|HS_URL|LK_API|MATRIX_URL|BASE_URL' calljanitor.py parley-gateway/*.py | cut -c1-170
echo "--- portal"
grep -n -E '127\.0\.0\.1|koifortune|/opt/|/var/|/etc/' proxy-portal/*.py | grep -v -E 'forwarded|noqa' | cut -c1-150 | head -30
