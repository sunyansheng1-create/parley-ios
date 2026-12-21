set -e
cd /opt/parley-gateway
cp call_service.py call_service.py.bak
install -m 644 /tmp/call_service.py call_service.py
python3 -m py_compile call_service.py && echo compiled
journalctl -u parley-call --since '-3min' --no-pager | tail -n 5

