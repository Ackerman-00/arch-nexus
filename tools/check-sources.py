#!/usr/bin/env python3
import glob
import re
import sys

bad = 0
for path in (sys.argv[1:] or sorted(glob.glob("packages/*/PKGBUILD"))):
    text = open(path).read()
    m = re.search(r"^pkgver=(.+)$", text, re.M)
    header = re.search(r"^# depends:.*$", text, re.M)
    if m and header:
        pkgver = m.group(1).strip().strip("'\"")
        found = re.search(r"\bfrom\s+\S+\s+([0-9][0-9A-Za-z.+~_-]*)", header.group(0))
        if found and found.group(1) != pkgver:
            print("FAIL %s: depends evidence header names payload %s but pkgver is %s"
                  % (path, found.group(1), pkgver))
            bad = 1
    arrays = {}
    for kind in ("source", "sha256sums"):
        for m in re.finditer(r"^%s(_[a-zA-Z0-9_]+)?=\(" % kind, text, re.M):
            depth = 0
            end = None
            for i in range(m.end() - 1, len(text)):
                if text[i] == "(":
                    depth += 1
                elif text[i] == ")":
                    depth -= 1
                    if depth == 0:
                        end = i
                        break
            if end is not None:
                arrays.setdefault(m.group(1) or "", {})[kind] = text[m.end():end]
    for suffix, pair in sorted(arrays.items()):
        src = pair.get("source")
        sha = pair.get("sha256sums")
        if src is None or sha is None:
            continue
        nsrc = len(re.findall(r"'[^']*'", src)) + len(re.findall(r'"[^"]*"', src))
        nsum = len(re.findall(r"'[0-9A-Fa-f]{64}'|\"[0-9A-Fa-f]{64}\"|'SKIP'|\"SKIP\"", sha))
        label = path if not suffix else "%s (%s%s)" % (path, "source", suffix)
        if nsrc != nsum:
            print("FAIL %s: %d sources but %d sha256sums - makepkg refuses this PKGBUILD" % (label, nsrc, nsum))
            bad = 1
if bad:
    sys.exit(1)
print("OK   source/sha256sums counts match")
