import re, sys
HOSTKEY = sys.argv[1]
for f in (r"C:\Users\min\parley-ios\.github\workflows\android.yml", r"C:\Users\min\parley-ios\.github\workflows\adhoc.yml"):
    s = open(f, encoding="utf-8").read()
    s = s.replace("parleydeploy@74.82.193.227", "parleydeploy@47.74.40.93")
    # the download site now lives on the Aliyun server: pin its (public) host key instead of the old secret
    s = s.replace("printf '%s\\n' \"$DEPLOY_KNOWN_HOSTS\" > ~/.ssh/known_hosts",
                  "printf '%s\\n' '" + HOSTKEY + "' > ~/.ssh/known_hosts")
    open(f, "w", encoding="utf-8", newline="\n").write(s)
    print(f, s.count("47.74.40.93"), s.count("DEPLOY_KNOWN_HOSTS\" >"))
