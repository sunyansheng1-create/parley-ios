#!/bin/bash
# prints "KEY=SECRET" of the first livekit key on this host (output goes straight to a secrets file, never to chat)
python3 - <<'PY'
import re
in_keys = False
for line in open("/opt/matrix/livekit.yaml"):
    if re.match(r"^keys\s*:", line):
        in_keys = True
        continue
    if in_keys:
        m = re.match(r"^\s+([^\s:#]+)\s*:\s*(\S+)\s*$", line)
        if m:
            print(m.group(1).strip("'\"") + "=" + m.group(2).strip("'\""))
            break
PY
