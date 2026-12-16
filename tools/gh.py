"""Tiny GitHub API helper using the Git Credential Manager token (never printed)."""
import json, subprocess, sys, urllib.request, zipfile, io

OWNER = "sunyansheng1-create"
REPO = "parley-ios"


def token():
    p = subprocess.run(["git", "credential", "fill"], input="protocol=https\nhost=github.com\n\n",
                       capture_output=True, text=True)
    for line in p.stdout.splitlines():
        if line.startswith("password="):
            return line.split("=", 1)[1]
    raise SystemExit("no token")


def api(path, method="GET", data=None, raw=False):
    req = urllib.request.Request("https://api.github.com" + path, method=method,
                                 data=json.dumps(data).encode() if data is not None else None,
                                 headers={"Authorization": "Bearer " + token(),
                                          "Accept": "application/vnd.github+json",
                                          "User-Agent": "parley-tools"})
    try:
        with urllib.request.urlopen(req) as r:
            body = r.read()
    except urllib.error.HTTPError as e:
        print("HTTP", e.code, e.read().decode()[:500])
        raise SystemExit(1)
    return body if raw else (json.loads(body) if body else {})


def runs(n=3):
    r = api(f"/repos/{OWNER}/{REPO}/actions/runs?per_page={n}")
    for x in r["workflow_runs"]:
        print(x["id"], x["name"], x["status"], x["conclusion"], x["head_sha"][:7], x["created_at"])
    return r["workflow_runs"]


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None


def fetch_log(job_id):
    req = urllib.request.Request(f"https://api.github.com/repos/{OWNER}/{REPO}/actions/jobs/{job_id}/logs",
                                 headers={"Authorization": "Bearer " + token(), "User-Agent": "parley-tools"})
    opener = urllib.request.build_opener(_NoRedirect)
    try:
        opener.open(req)
    except urllib.error.HTTPError as e:
        loc = e.headers.get("Location")
        if e.code in (301, 302, 307) and loc:
            with urllib.request.urlopen(loc) as r:
                return r.read().decode("utf-8", "replace")
        raise
    return ""


def logs(run_id, grep=None, tail=80):
    jobs = api(f"/repos/{OWNER}/{REPO}/actions/runs/{run_id}/jobs")["jobs"]
    for j in jobs:
        print("JOB", j["name"], j["status"], j["conclusion"])
        for s in j["steps"]:
            print("  step", s["number"], s["name"], s["conclusion"])
        data = fetch_log(j["id"])
        lines = data.splitlines()
        if grep:
            import re
            lines = [l for l in lines if re.search(grep, l)]
        print("\n".join(lines[-tail:]))


def set_secret(name, value):
    import base64
    from nacl import encoding, public
    k = api(f"/repos/{OWNER}/{REPO}/actions/secrets/public-key")
    pk = public.PublicKey(k["key"].encode(), encoding.Base64Encoder())
    enc = base64.b64encode(public.SealedBox(pk).encrypt(value.encode())).decode()
    api(f"/repos/{OWNER}/{REPO}/actions/secrets/{name}", "PUT", {"encrypted_value": enc, "key_id": k["key_id"]})
    print("secret set:", name)


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "secret":  # secret NAME value | secret NAME @file
        v = sys.argv[3]
        if v.startswith("@"):
            v = open(v[1:], encoding="utf-8").read()
        set_secret(sys.argv[2], v)
    elif cmd == "dispatch":  # dispatch adhoc.yml [force]
        api(f"/repos/{OWNER}/{REPO}/actions/workflows/{sys.argv[2]}/dispatches", "POST",
            {"ref": "main", "inputs": {"force": "true"} if len(sys.argv) > 3 else {}})
        print("dispatched")
    elif cmd == "runs":
        runs()
    elif cmd == "logs":
        logs(sys.argv[2], sys.argv[3] if len(sys.argv) > 3 else None, int(sys.argv[4]) if len(sys.argv) > 4 else 80)

