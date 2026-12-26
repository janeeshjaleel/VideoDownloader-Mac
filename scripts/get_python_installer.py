"""Downloads the newest stable Python installer for macOS from python.org (the official source),
for the .dmg. Run by GitHub's Mac build machine. It checks the file against python.org's own
checksum; the workflow then also checks Apple's signature and notarization on it.
Usage: python3 scripts/get_python_installer.py OUTPUT_DIR"""
import hashlib
import json
import re
import sys
import urllib.request
from pathlib import Path

API = "https://www.python.org/api/v2/downloads"
out_dir = Path(sys.argv[1])
out_dir.mkdir(parents=True, exist_ok=True)


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "VideoDownloader-Mac-build"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


def version(name):
    m = re.fullmatch(r"Python (\d+)\.(\d+)\.(\d+)", name.strip())
    return tuple(map(int, m.groups())) if m else None


releases = json.loads(get(f"{API}/release/?is_published=true&pre_release=false"))
stable = [(version(r["name"]), r) for r in releases if version(r["name"]) and version(r["name"])[0] == 3]
stable.sort(key=lambda x: x[0])
for ver, rel in reversed(stable):
    rid = rel["resource_uri"].rstrip("/").split("/")[-1]
    files = json.loads(get(f"{API}/release_file/?release={rid}"))
    mac = [f for f in files if "macos" in f["name"].lower() and f["url"].endswith(".pkg")]
    if mac:
        f = mac[0]
        break
else:
    sys.exit("No macOS installer found on python.org")

url = f["url"]
if not url.startswith("https://www.python.org/ftp/python/"):
    sys.exit(f"Refusing a download that isn't from python.org: {url}")
data = get(url)
want_sha = (f.get("sha256_sum") or "").strip().lower()
want_md5 = (f.get("md5_sum") or "").strip().lower()
if want_sha:
    ok = hashlib.sha256(data).hexdigest() == want_sha
elif want_md5:
    ok = hashlib.md5(data).hexdigest() == want_md5
else:
    ok = False
if not ok:
    sys.exit("The Python installer doesn't match python.org's checksum")
name = f"Install Python {'.'.join(map(str, ver))}.pkg"
(out_dir / name).write_bytes(data)
print(f"{name} from {url}, {len(data)//1024//1024} MB, checksum matches python.org")
