#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2

listed=$(python3 - <<'PY'
import re

ids = set()
for path in ("AGENTS.md", ".github/workflows/opencode-schedule.yml"):
    for line in open(path):
        if ".opencode/skills" in line and "skills" in line:
            ids.update(re.findall(r"`([a-z0-9]+(?:-[a-z0-9]+)+)`", line))
print("\n".join(sorted(ids)))
PY
) || exit 1

fail=0
for id in $listed; do
  [ -f ".opencode/skills/$id/SKILL.md" ] || {
    echo "FAIL listed but missing: .opencode/skills/$id/SKILL.md"
    fail=1
  }
done
for dir in .opencode/skills/*/; do
  id=$(basename "$dir")
  printf '%s\n' "$listed" | grep -qxF -- "$id" || {
    echo "FAIL present but unlisted: $id"
    fail=1
  }
done
#skill-pins:agents-authoritative-divergence-fails-the-run
python3 - <<'PY' || fail=1
import re, sys

def pins(path):
    return set(re.findall(r"@([0-9a-f]{7,40})\b", open(path).read()))

agents = pins("AGENTS.md")
workflow = pins(".github/workflows/opencode-schedule.yml")
if not agents:
    print("FAIL AGENTS.md names no mirror skill pins (@<sha>)")
    sys.exit(1)
if agents != workflow:
    print(f"FAIL skill pins diverge: AGENTS={sorted(agents)} workflow={sorted(workflow)} (fix in the same run; AGENTS.md is authoritative)")
    sys.exit(1)
print("OK   skill pins agree AGENTS/workflow")
PY
[ "$fail" -eq 0 ] && echo "OK   skill list matches .opencode/skills"
#skill-links:mirrored-skill-docs-reference-sibling-files
python3 - <<'PY' || fail=1
import glob, os, re, sys

bad = []
for path in glob.glob(".opencode/skills/**/*.md", recursive=True):
    base = os.path.dirname(path)
    for m in re.finditer(r"\[[^\]]*\]\(([^)]+)\)", open(path).read()):
        target = m.group(1).split("#")[0]
        if not target or "://" in target or target.startswith("/"):
            continue
        if not os.path.exists(os.path.join(base, target)):
            bad.append(f"{path}: broken link {target}")
if bad:
    print("\n".join("FAIL " + b for b in bad))
    sys.exit(1)
print("OK   skill markdown links resolve")
PY
exit "$fail"
