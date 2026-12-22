h() { printf '%s' "$1" | sha256sum | cut -c1-10; }
A=$(grep -E 'mxkey' /opt/matrix/livekit.yaml | head -1 | sed 's/.*mxkey: *//')
echo "aliyun yaml mxkey secret hash: $(h "$A")"
B=$(grep -E 'mxkey' /opt/livekit/livekit.yaml 2>/dev/null | head -1 | sed 's/.*mxkey: *//')
echo "(bwh yaml copy not on aliyun)"
J=$(grep '^LK_SECRET=' /etc/calljanitor.env | cut -d= -f2-)
echo "janitor env LK_SECRET hash: $(h "$J")"
L2=$(grep '^LK2_SECRET=' /etc/parley-gateway/lk2.env | cut -d= -f2-)
echo "lk2 secret hash: $(h "$L2")"
grep -E '^LK_KEY=' /etc/calljanitor.env | sed 's/=.*/=<key>/'
