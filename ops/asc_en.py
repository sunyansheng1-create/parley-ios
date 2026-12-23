import sys; sys.path.insert(0,"tools")
import asc
IID="c5a7a5ac-9ff6-4a41-b322-a640bfe2eea0"
for n in ["Parley Messenger", "Parley - Simple Chat", "Parley: Chat & Calls", "Parley Talk", "HK Parley"]:
    try:
        r = asc.api("/v1/appInfoLocalizations", "POST", {"data": {"type": "appInfoLocalizations", "attributes": {"locale": "en-US", "name": n, "subtitle": "Simple, focused messaging", "privacyPolicyUrl": "https://im.koifortune.top/privacy"}, "relationships": {"appInfo": {"data": {"type": "appInfos", "id": IID}}}}})
        print("NAME OK:", n); break
    except SystemExit:
        print("taken:", n)
