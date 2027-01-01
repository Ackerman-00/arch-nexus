#!/usr/bin/env python3
"""check-dep-floors.py [PKGBUILD...] - every >= version floor in depends/optdepends must be met by live core+extra.

Exit 0 when all floors hold (or the live db is unavailable -> WARN), 1 on any FAIL line.
"""
import glob
import io
import re
import sys
import tarfile
import urllib.request

UA = {"User-Agent": "arch-nexus-dep-floors/1.0"}
DB_URL = "https://geo.mirror.pkgbuild.com/%s/os/x86_64/%s.db"


def isalnum(c):
    return c.isascii() and c.isalnum()


def isdigit(c):
    return "0" <= c <= "9"


def isalpha(c):
    return c.isascii() and c.isalpha()


def rpmvercmp(a, b):
    if a == b:
        return 0
    i = j = 0
    n, m = len(a), len(b)
    while i < n and j < m:
        si, sj = i, j
        while i < n and not isalnum(a[i]):
            i += 1
        while j < m and not isalnum(b[j]):
            j += 1
        if not (i < n and j < m):
            break
        if (i - si) != (j - sj):
            return -1 if (i - si) < (j - sj) else 1
        p1, p2 = i, j
        if isdigit(a[p1]):
            while i < n and isdigit(a[i]):
                i += 1
            while j < m and isdigit(b[j]):
                j += 1
            isnum = True
        else:
            while i < n and isalpha(a[i]):
                i += 1
            while j < m and isalpha(b[j]):
                j += 1
            isnum = False
        if p1 == i:
            return -1
        if p2 == j:
            return 1 if isnum else -1
        s1, s2 = a[p1:i], b[p2:j]
        if isnum:
            s1 = s1.lstrip("0")
            s2 = s2.lstrip("0")
            if len(s1) != len(s2):
                return 1 if len(s1) > len(s2) else -1
        if s1 != s2:
            return -1 if s1 < s2 else 1
    if i >= n and j >= m:
        return 0
    one = a[i] if i < n else ""
    two = b[j] if j < m else ""
    if (not one and not isalpha(two)) or isalpha(one):
        return -1
    return 1


def parse_evr(v):
    s = 0
    while s < len(v) and isdigit(v[s]):
        s += 1
    dash = v.rfind("-", s)
    if s < len(v) and v[s] == ":":
        epoch = v[:s] or "0"
        start = s + 1
    else:
        epoch = "0"
        start = 0
    if dash >= start:
        return epoch, v[start:dash], v[dash + 1:]
    return epoch, v[start:], None


def vercmp(a, b):
    e1, v1, r1 = parse_evr(a)
    e2, v2, r2 = parse_evr(b)
    ret = rpmvercmp(e1, e2)
    if ret == 0:
        ret = rpmvercmp(v1, v2)
        if ret == 0 and r1 is not None and r2 is not None:
            ret = rpmvercmp(r1, r2)
    return -1 if ret < 0 else (1 if ret > 0 else 0)


def array_entries(text, name):
    m = re.search(r"^%s=\(" % name, text, re.M)
    if not m:
        return []
    depth = 0
    for i in range(m.end() - 1, len(text)):
        if text[i] == "(":
            depth += 1
        elif text[i] == ")":
            depth -= 1
            if depth == 0:
                return re.findall(r"'([^']+)'", text[m.end():i])
    return []


def load_versions():
    versions = {}
    fetched = 0
    for repo in ("core", "extra"):
        url = DB_URL % (repo, repo)
        try:
            req = urllib.request.Request(url, headers=UA)
            with urllib.request.urlopen(req, timeout=180) as r:
                data = r.read()
            tf = tarfile.open(fileobj=io.BytesIO(data), mode="r:gz")
            for m in tf:
                if not m.isfile() or not m.name.endswith("/desc"):
                    continue
                fh = tf.extractfile(m)
                if fh is None:
                    continue
                desc = fh.read().decode("utf-8", "replace").splitlines()
                name = version = None
                section = None
                for line in desc:
                    if line.startswith("%") and line.endswith("%"):
                        section = line
                    elif section == "%NAME%":
                        name = line.strip()
                        section = None
                    elif section == "%VERSION%":
                        version = line.strip()
                        section = None
                if name and version:
                    versions[name] = version
            fetched += 1
        except Exception as exc:
            print("WARN: %s.db unavailable (%s)" % (repo, exc))
    if fetched < 2:
        print("WARN: live core/extra db incomplete - dependency floors not re-checked")
        return None
    return versions


def main():
    paths = sys.argv[1:] or sorted(glob.glob("packages/*/PKGBUILD"))
    floors = []
    for path in paths:
        text = open(path).read()
        for array in ("depends", "optdepends"):
            for dep in array_entries(text, array):
                m = re.fullmatch(r"([^<>=:]+)>=([^<>=:]+)", dep.strip())
                if m:
                    floors.append((path, array, m.group(1).strip(), m.group(2).strip()))
    if not floors:
        print("OK   no dependency version floors")
        return 0
    versions = load_versions()
    if versions is None:
        return 0
    bad = 0
    for path, array, name, floor in floors:
        live = versions.get(name)
        if live is None:
            print("FAIL %s: %s %s>=%s names a package missing from live core+extra" % (path, array, name, floor))
            bad = 1
        elif vercmp(live, floor) < 0:
            print("FAIL %s: %s %s>=%s is unmet by live core+extra version %s" % (path, array, name, floor, live))
            bad = 1
        else:
            print("OK   %s>=%s satisfied by live %s" % (name, floor, live))
    if bad:
        return 1
    print("OK   every dependency floor is met by live core+extra")
    return 0


if __name__ == "__main__":
    sys.exit(main())
