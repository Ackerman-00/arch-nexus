#!/bin/sh
""":"
exec python3 "$0" "$@"
"""
"""hunt.py - machine-checked hunt categories against live sources. Exit 1 = a FAIL line was printed."""
import glob
import re
import subprocess
import sys
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET

UA = {"User-Agent": "arch-nexus-hunt/1.0"}
bad = 0


def hunt(cat, ok, detail):
    global bad
    print(f"hunt: {cat} - {'PASS' if ok else 'FAIL'} - {detail}")
    if not ok:
        bad = 1


def fetch(url, method="GET"):
    req = urllib.request.Request(url, headers=UA, method=method)
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.status, r.headers, r.read() if method == "GET" else b""


# news: newest Arch items, read before updating anything (rolling release)
try:
    _, _, body = fetch("https://archlinux.org/feeds/news/")
    items = ET.fromstring(body).findall(".//item")
    latest = "; ".join((it.findtext("title") or "?").strip() for it in items[:3])
    hunt("news", bool(items), f"latest: {latest}")
except Exception as exc:
    hunt("news", False, f"feed fetch failed: {exc}")

# sources: source/sha256sums counts per PKGBUILD (offline)
out = subprocess.run([sys.executable, "tools/check-sources.py"], capture_output=True, text=True)
hunt("sources", out.returncode == 0, (out.stdout or out.stderr).strip().splitlines()[-1] if (out.stdout or out.stderr) else "no output")

# upstream-head: every distfile URL answers today (no download - teardown.sh owns bytes)
for path in sorted(glob.glob("packages/*/PKGBUILD")):
    text = open(path).read()
    m = re.search(r"^source=\(\s*'([^']+)'", text, re.M) or re.search(r'^source=\(\s*"([^"]+)"', text, re.M)
    if not m:
        hunt("upstream-head", False, f"{path}: no source URL parsed")
        continue
    url = m.group(1).split("::")[-1]
    #expand:$pkgver-in-source-url
    vm = re.search(r"^pkgver=([^\s'\"]+)", text, re.M)
    if vm:
        url = url.replace("${pkgver}", vm.group(1)).replace("$pkgver", vm.group(1))
    try:
        status, headers, _ = fetch(url, method="HEAD")
        hunt("upstream-head", status == 200, f"{path}: HTTP {status} size={headers.get('Content-Length', '?')} modified={headers.get('Last-Modified', '?')}")
    except Exception as exc:
        hunt("upstream-head", False, f"{path}: {exc}")

# models: cascade leader + catalog announcements, live
out = subprocess.run(["bash", "tools/model-cascade.sh"], capture_output=True, text=True, timeout=90)
lines = out.stdout.strip().splitlines()
notes = out.stderr.strip().replace("\n", "; ")
hunt("models", bool(lines), f"leader={lines[0] if lines else 'none'} {notes}".strip())

# readme: every package is documented at the repo root
readme = open("README.md").read() if glob.glob("README.md") else ""
missing = [p.split("/")[1] for p in sorted(glob.glob("packages/*/PKGBUILD")) if p.split("/")[1] not in readme]
hunt("readme", not missing, "all packages listed" if not missing else f"missing from README: {', '.join(missing)}")

# news-urls: AGENTS and workflow name the live feed, never the dead one
texts = open("AGENTS.md").read() + open(".github/workflows/opencode-schedule.yml").read()
dead = "archlinux.org/news/feed/" in texts
live = "archlinux.org/feeds/news/" in texts
try:
    status, _, _ = fetch("https://archlinux.org/feeds/news/", method="HEAD")
except Exception:
    status = 0
hunt("news-urls", live and not dead and status == 200, f"feeds/news present={live} dead-url-present={dead} HTTP={status}")

# deps: verify-arch-nexus.sh owns the live core/extra index check (streams two tarballs)
print("hunt: deps - SKIP - owned by tools/verify-arch-nexus.sh (live core/extra .files index)")

sys.exit(bad)
