import sys, json; sys.path.insert(0,"tools")
import asc
APP="6848028742"; VID="dc6f9f82-bda3-43f7-8729-1f19599d8d72"; IID="c5a7a5ac-9ff6-4a41-b322-a640bfe2eea0"
VLOC="db2e9c0c-d4c8-4dfa-ab1d-fab5d3dcc196"; ILOC="7fa2e6ee-5dce-4b7e-80ec-44d40f850366"
def tryapi(label, *a, **k):
    try:
        r = asc.api(*a, **k); print("OK  ", label); return r
    except SystemExit:
        print("FAIL", label); return None
pw = [l.split(": ",1)[1].strip() for l in open(r"C:\Users\min\parley-secrets\demo-accounts.txt") if l.startswith("password")][0]

ZH = dict(
 desc="""Parley 是一款简洁、专注的即时通讯应用，让你和朋友、家人、团队随时保持联系。

【聊天】
• 单聊与群聊，支持新建群组、邀请成员
• 发送文字、表情、图片、语音留言和文件
• 回复、转发、表情回应，并可搜索聊天记录
• 置顶、静音聊天，设置联系人备注

【语音通话】
• 一对一语音通话，清晰稳定
• 锁屏状态下也能收到来电并接听

【隐私与安全】
• 支持举报不当内容和拉黑用户，已拉黑的用户可随时解除
• 可在应用内随时删除账号及相关数据
• 我们不投放广告，也不会出售你的个人信息

【使用提示】
• 需要注册账号后使用，用户名由 3-24 位小写字母、数字或 . _ - 组成
• 语音通话需要麦克风权限，拍照和发送位置需要对应权限，均在使用时才会询问

用户协议：https://im.koifortune.top/terms.html
隐私政策：https://im.koifortune.top/privacy.html""",
 kw="聊天,即时通讯,群聊,语音通话,私信,消息,团队沟通,文件传输,朋友,通话",
 promo="简洁好用的即时通讯：单聊、群聊、图片文件、语音通话，一应俱全。",
 sub="简洁、专注的即时通讯")
EN = dict(
 desc="""Parley is a simple, focused messaging app that keeps you in touch with friends, family and teams.

CHAT
• One-to-one and group chats; create groups and invite people
• Send text, emoji, photos, voice messages and files
• Reply, forward, react with emoji, and search your conversations
• Pin and mute chats, and set nicknames for contacts

VOICE CALLS
• Clear one-to-one voice calls
• Receive and answer calls even when the screen is locked

PRIVACY & SAFETY
• Report inappropriate content and block users; unblock any time
• Delete your account and its data from inside the app
• No ads, and we never sell your personal information

GOOD TO KNOW
• An account is required. Usernames are 3-24 characters: lowercase letters, digits and . _ -
• The app asks for microphone, camera, photo and location access only when you use the related feature
• The interface language is Simplified Chinese

Terms of Use: https://im.koifortune.top/terms.html
Privacy Policy: https://im.koifortune.top/privacy.html""",
 kw="chat,messenger,messaging,group chat,voice call,private message,team,file sharing,friends,call",
 promo="Simple messaging: one-to-one and group chats, photos, files and voice calls.",
 sub="Simple, focused messaging")
URLS = dict(supportUrl="https://im.koifortune.top/support", marketingUrl="https://im.koifortune.top/")

step = sys.argv[1] if len(sys.argv) > 1 else "all"
if step in ("meta", "all"):
    tryapi("version loc zh", f"/v1/appStoreVersionLocalizations/{VLOC}", "PATCH", {"data": {"type": "appStoreVersionLocalizations", "id": VLOC, "attributes": dict(description=ZH["desc"], keywords=ZH["kw"], promotionalText=ZH["promo"], **URLS)}})
    tryapi("version loc en", "/v1/appStoreVersionLocalizations", "POST", {"data": {"type": "appStoreVersionLocalizations", "attributes": dict(locale="en-US", description=EN["desc"], keywords=EN["kw"], promotionalText=EN["promo"], **URLS), "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": VID}}}}})
    tryapi("info loc zh", f"/v1/appInfoLocalizations/{ILOC}", "PATCH", {"data": {"type": "appInfoLocalizations", "id": ILOC, "attributes": {"subtitle": ZH["sub"], "privacyPolicyUrl": "https://im.koifortune.top/privacy"}}})
    tryapi("info loc en", "/v1/appInfoLocalizations", "POST", {"data": {"type": "appInfoLocalizations", "attributes": {"locale": "en-US", "name": "Parley Chat", "subtitle": EN["sub"], "privacyPolicyUrl": "https://im.koifortune.top/privacy"}, "relationships": {"appInfo": {"data": {"type": "appInfos", "id": IID}}}}})
    tryapi("version attrs", f"/v1/appStoreVersions/{VID}", "PATCH", {"data": {"type": "appStoreVersions", "id": VID, "attributes": {"copyright": "2026 KAIFU HOLDING LIMITED", "releaseType": "MANUAL"}}})
if step in ("cat", "all"):
    tryapi("categories", f"/v1/appInfos/{IID}", "PATCH", {"data": {"type": "appInfos", "id": IID, "relationships": {
        "primaryCategory": {"data": {"type": "appCategories", "id": "SOCIAL_NETWORKING"}},
        "secondaryCategory": {"data": {"type": "appCategories", "id": "PRODUCTIVITY"}}}}})
    tryapi("content rights", f"/v1/apps/{APP}", "PATCH", {"data": {"type": "apps", "id": APP, "attributes": {"contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT"}}})
if step in ("age", "all"):
    N = "NONE"
    attrs = dict(alcoholTobaccoOrDrugUseOrReferences=N, contests=N, gamblingSimulated=N, gunsOrOtherWeapons=N, horrorOrFearThemes=N, matureOrSuggestiveThemes=N,
        medicalOrTreatmentInformation=N, profanityOrCrudeHumor=N, sexualContentGraphicAndNudity=N, sexualContentOrNudity=N,
        violenceCartoonOrFantasy=N, violenceRealistic=N, violenceRealisticProlongedGraphicOrSadistic=N,
        gambling=False, lootBox=False, advertising=False, ageAssurance=False, healthOrWellnessTopics=False, parentalControls=False,
        unrestrictedWebAccess=False, socialMedia=False, messagingAndChat=True, userGeneratedContent=True)
    tryapi("age rating", f"/v1/ageRatingDeclarations/{IID}", "PATCH", {"data": {"type": "ageRatingDeclarations", "id": IID, "attributes": attrs}})
if step in ("review", "all"):
    tryapi("review detail", "/v1/appStoreReviewDetails", "POST", {"data": {"type": "appStoreReviewDetails", "attributes": {
        "contactFirstName": "木友", "contactLastName": "张", "contactPhone": "+8615622893770", "contactEmail": "cert@hkkaifu.com",
        "demoAccountRequired": True, "demoAccountName": "parley_review", "demoAccountPassword": pw,
        "notes": "Parley is a messaging app (Matrix-based). Sign in with the demo account above; the homeserver is preconfigured, no extra setup is needed. "
                 "Account parley_demo (same password) is another user that can be messaged. The UI language is Simplified Chinese.\n"
                 "User safety (UGC): in any chat tap the contact/group name for 'Report' and 'Block'; blocked users are listed and can be unblocked under Settings > Blocked users. "
                 "Account deletion is available in Settings > Delete account. Terms: https://im.koifortune.top/terms.html, Privacy: https://im.koifortune.top/privacy.\n"
                 "Voice calls need a second device/account; microphone permission is requested at call time. Background modes (voip, audio, remote-notification) are used for incoming call and message notifications."},
        "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": VID}}}}})

