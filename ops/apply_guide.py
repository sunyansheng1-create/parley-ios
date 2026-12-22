p = r"C:\Users\min\parley-ios\android\app\src\main\java\com\hkkaifu\parley\MainActivity.kt"
s = open(p, encoding="utf-8").read()
marker = "/** Android phones (Huawei, Xiaomi, OPPO"
i = s.index(marker)
new = open(r"C:\Users\min\parley-ios\ops\new_guide.kt.txt", encoding="utf-8").read()
s = s[:i] + new
# create channels as soon as the app starts (a Huawei push notification message needs the channel to exist)
s = s.replace("        handleIntent(intent)\n        if (Build.VERSION.SDK_INT >= 33) {",
              "        handleIntent(intent)\n        Notifier.ensureChannels(this)\n        if (Build.VERSION.SDK_INT >= 33) {", 1)
open(p, "w", encoding="utf-8", newline="\n").write(s)
print("ok", s.count("Notifier.ensureChannels(this)"))
