#!/usr/bin/env python3
import glob
import re
import sys

bad = 0
for path in (sys.argv[1:] or sorted(glob.glob("packages/*/PKGBUILD"))):
    text = open(path).read()
    arrays = {}
    for kind in ("source", "sha256sums"):
        for m in re.finditer(r"^%s(_[a-zA-Z0-9_]+)?=\((.*?)\)" % kind, text, re.M | re.S):
            arrays.setdefault(m.group(1) or "", {})[kind] = m.group(2)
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
