#!/usr/bin/env bash
# check-fresh-install.sh - static invariants for a sudden fresh-Arch build
# Pure bash + python3, no docker/makepkg: the clean-container build is build-all.sh
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2
FAIL=0
fail() { echo "FAIL $1"; FAIL=1; }
ok() { echo "OK   $1"; }

echo "== packages present with matching source/sha256sums =="
ls packages/*/PKGBUILD >/dev/null 2>&1 \
  && ok "packages/*/PKGBUILD present" || fail "no packages/*/PKGBUILD found"
python3 tools/check-sources.py || FAIL=1

#source-https:vendor-distfiles-are-the-trust-root-never-plain-http
echo "== source URLs are https =="
python3 - <<'PY' || FAIL=1
import glob, re, sys
bad = []
for path in sorted(glob.glob("packages/*/PKGBUILD")):
    text = open(path).read()
    m = re.search(r"^source=\(", text, re.M)
    if not m:
        continue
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
    if end is None:
        continue
    for entry in re.findall(r"'([^']*)'|\"([^\"]*)\"", text[m.end():end]):
        raw = entry[0] or entry[1]
        url = raw.split("::", 1)[-1]
        if "://" in url and not url.startswith("https://"):
            bad.append(f"{path}: non-https source URL {url}")
if bad:
    print("\n".join("FAIL " + b for b in bad))
    sys.exit(1)
print("OK   all source URLs use https")
PY

echo "== docker refs float (archlinux:latest, never pinned) =="
if grep -rnE "(archlinux|nixos/nix|nixpkgs/nix[a-z-]*):[0-9]|@sha256:" .github/workflows/ AGENTS.md tools/build-all.sh tools/aur-push.sh 2>/dev/null; then
  fail "pinned docker image ref found - use a floating latest tag"
else
  ok "no pinned docker refs"
fi
grep -q "archlinux:latest" tools/build-all.sh \
  && ok "build-all floats on archlinux:latest" || fail "build-all does not reference archlinux:latest"

echo "== opencode model pins are live =="
python3 - <<'PY' || FAIL=1
import glob, json, re, sys
rank = []
for line in open("tools/model-rank.txt"):
    line = line.split("#", 1)[0].strip()
    if line:
        rank.append(line)
rank_set = set(rank)
cfg = json.load(open("opencode.json"))
found = {}
def add(mid, where):
    found.setdefault(mid, []).append(where)
add(cfg.get("model", "").removeprefix("opencode/"), "opencode.json model")
for name, a in (cfg.get("agents") or {}).items():
    add((a.get("model") or "").removeprefix("opencode/"), f"opencode.json agents.{name}")
for mid in ((cfg.get("providers") or {}).get("opencode") or {}).get("models") or {}:
    add(mid, "opencode.json providers.opencode.models")
for wf in sorted(glob.glob(".github/workflows/*.yml")):
    for m in re.finditer(r"opencode/([a-z0-9._-]+)", open(wf).read()):
        mid = m.group(1)
        if mid == "big-pickle" or mid.endswith("-free") or mid in rank_set:
            add(mid, wf)
bad = {k: v for k, v in found.items() if k and k not in rank_set}
for k, where in bad.items():
    print(f"FAIL model '{k}' not in tools/model-rank.txt (retired/vetoed?): {sorted(set(where))}")
#leader-sync:model-rank-leader-must-match-defaults-workflow-fallbacks-and-literal-pins
leader = rank[0] if rank else ""
if not leader:
    print("FAIL tools/model-rank.txt has no ranked model")
    bad["leader"] = ["tools/model-rank.txt"]
elif cfg.get("model") != f"opencode/{leader}":
    print(f"FAIL opencode.json default {cfg.get('model')} is not model-rank leader opencode/{leader}")
    bad["leader"] = ["opencode.json"]
else:
    agent_bad = [(name, a.get("model")) for name, a in (cfg.get("agents") or {}).items()
                 if a.get("model") and a.get("model") != f"opencode/{leader}"]
    wf_bad = []
    for wf in sorted(glob.glob(".github/workflows/*.yml")):
        wftext = open(wf).read()
        for m in re.finditer(r"CASCADE=\(([^)]*)\)", wftext):
            tokens = m.group(1).split()
            expected = [f"opencode/{mid}" for mid in rank[:len(tokens)]]
            if not tokens or tokens != expected:
                wf_bad.append((wf, f"cascade fallback {' '.join(tokens) or 'missing'} is not the top {len(tokens)} of model-rank.txt"))
        for m in re.finditer(r'"model"\s*:\s*"opencode/([a-z0-9._-]+)"', wftext):
            if m.group(1) != leader:
                wf_bad.append((wf, f"literal model pin {m.group(1)}"))
    if agent_bad:
        print(f"FAIL opencode.json agent defaults {agent_bad} are not model-rank leader opencode/{leader}")
        bad["leader"] = ["opencode.json"]
    elif wf_bad:
        for wf, what in wf_bad:
            print(f"FAIL {wf}: {what} is not model-rank leader opencode/{leader}")
        bad["leader"] = sorted({wf for wf, _ in wf_bad})
print(f"OK   {len(found)} model ids pinned, all live" if not bad else f"FAIL {len(bad)} stale model id(s)/leader drift")
sys.exit(1 if bad else 0)
PY

echo "== electron sandbox policy =="
if grep -rn -- --no-sandbox packages/*/PKGBUILD 2>/dev/null; then
  fail "a PKGBUILD passes --no-sandbox (sandbox fully off) - remove chrome-sandbox instead"
else
  ok "no --no-sandbox in PKGBUILDs"
fi
for p in packages/*/PKGBUILD; do
  if grep -q "AppImage\|squashfs-root\|/opt/" "$p" && ! grep -q "rm -f .*chrome-sandbox" "$p"; then
    fail "$p ships an Electron-style payload but does not remove chrome-sandbox (userns sandbox fallback)"
  fi
done
[ "$FAIL" -eq 0 ] && ok "payload PKGBUILDs remove chrome-sandbox"

echo "== arch news feed =="
grep -q "https://archlinux.org/feeds/news/" AGENTS.md \
  && ok "AGENTS.md names the live news feed" || fail "AGENTS.md does not name https://archlinux.org/feeds/news/"
if grep -rn "archlinux.org/news/feed/" AGENTS.md .github/workflows/; then
  fail "stale 404 news URL /news/feed/ still referenced - the live feed is /feeds/news/"
else
  ok "no stale /news/feed/ URL"
fi

#prebuilt-debug:prebuilt payloads contain no debug info; strip/debug left on emits gdb-add-index noise and builds an unusable debug package
echo "== prebuilt payload strip/debug options =="
prebuilt_bad=0
for p in packages/*/PKGBUILD; do
  if grep -qE '^source=.*\.(deb|AppImage)|squashfs-root|/opt/' "$p" && ! grep -qx "options=('!strip' '!debug')" "$p"; then
    fail "$p repacks a prebuilt payload without options=('!strip' '!debug')"
    prebuilt_bad=1
  fi
done
[ "$prebuilt_bad" -eq 0 ] && ok "prebuilt payloads set options=('!strip' '!debug')"

#gcc-libs-split:Arch-news-2026-12-24-replaces-gcc-libs-with-libgcc-libstdc++-etc
echo "== gcc-libs split and license ids =="
python3 - <<'PY' || FAIL=1
import glob, re, sys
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
bad = []
for path in sorted(glob.glob("packages/*/PKGBUILD")):
    text = open(path).read()
    for array in ("depends", "optdepends"):
        for dep in array_entries(text, array):
            if re.split(r"[<>=:]", dep)[0].strip() == "gcc-libs":
                bad.append(f"FAIL {path}: {array} uses gcc-libs (removed with next gcc release; use libgcc/libstdc++/etc)")
    if any(lic.strip() == "custom" for lic in array_entries(text, "license")):
        bad.append(f"FAIL {path}: bare 'custom' license is not an SPDX id (use LicenseRef-*)")
if bad:
    print("\n".join(bad))
    sys.exit(1)
print("OK   no package depends on gcc-libs")
print("OK   license ids are SPDX (or LicenseRef-*)")
PY

echo "== comment policy (short labels, no multi-line blocks) =="
python3 - <<'PY' || FAIL=1
import glob, sys
bad = []
files = [f for pat in ("packages/*/PKGBUILD", "tools/*.sh") for f in glob.glob(pat)]
for f in sorted(set(files)):
    run = []
    for i, l in enumerate(open(f, errors="ignore").read().splitlines() + [""], 1):
        s = l.strip()
        if s.startswith("#") and not s.startswith("#!"):
            run.append(i)
        else:
            if len(run) > 2:
                bad.append(f"{f}:{run[0]} ({len(run)} lines)")
            run = []
for b in bad:
    print("FAIL comment block over 2 lines:", b)
print("OK   no comment block over 2 lines in PKGBUILDs/tools" if not bad else f"FAIL {len(bad)} comment block(s) - trim to a one-line label")
sys.exit(1 if bad else 0)
PY

#docker-c-quoting:single-quote-inside-breaks-the-container-script
echo "== docker -c quoting =="
python3 - <<'PY' || FAIL=1
import glob, re, sys
bad = []
for f in sorted(glob.glob("tools/*.sh")):
    for m in re.finditer(r"-c '\n(.*?)\n\s*'", open(f).read(), re.S):
        if "'" in m.group(1):
            bad.append(f + ": stray single quote")
        if re.search(r"(?m)^\s+rc=\$\?\s*$", m.group(1)):
            bad.append(f + ": bare rc=$? under set -e never runs")
for b in bad:
    print("FAIL docker -c hazard:", b)
print("OK   no stray single quote in docker -c blocks" if not bad else "FAIL docker -c quoting")
sys.exit(1 if bad else 0)
PY

echo "== model-rank benchmark re-read freshness =="
python3 - <<'PY' || FAIL=1
import datetime, re, sys
dates = [datetime.date.fromisoformat(d) for d in re.findall(r"re-read (\d{4}-\d{2}-\d{2})", open("tools/model-rank.txt").read())]
if not dates:
    print("FAIL no dated leader re-read line in tools/model-rank.txt")
    sys.exit(1)
age = (datetime.date.today() - max(dates)).days
if age > 45:
    print(f"FAIL newest model re-read is {age}d old (>45d) - websearch live benchmarks and re-rank")
    sys.exit(1)
print(f"OK   model re-read {max(dates)} ({age}d old)")
PY

echo "== skills parity =="
bash tools/check-skills.sh || FAIL=1

echo "== AUR publish detection is version-compared (self-healing) =="
grep -q "aur.archlinux.org/rpc" .github/workflows/opencode-schedule.yml \
  && ok "publish detection compares repo versions against live AUR" || fail "publish detection is diff-based - a failed AUR push would strand the bump unpublished forever"

#dep-floor-check:version-floors-must-be-verified-against-live-core-extra
echo "== dependency floors checked live =="
grep -q "tools/check-dep-floors.py" tools/verify-arch-nexus.sh \
  && ok "verify-arch-nexus.sh re-checks depends version floors against live core+extra" \
  || fail "verify-arch-nexus.sh does not run tools/check-dep-floors.py"

#portal-backends:frontend-without-backend-leaves-file-picker-dead
echo "== portal backend optdepends =="
portal_bad=0
for p in packages/*/PKGBUILD; do
  if grep -q "'xdg-desktop-portal:" "$p" && ! grep -q "'xdg-desktop-portal-" "$p"; then
    echo "FAIL $p declares xdg-desktop-portal frontend but no backend optdep"
    portal_bad=1
  fi
done
if [ "$portal_bad" -eq 0 ]; then
  ok "portal frontend optdeps ship a backend"
else
  fail "portal frontend without backend (see above)"
fi

#issue-queue:prompt-permissions-and-verifier-gate-all-present
echo "== issue/PR queue wired =="
grep -q "ISSUE AND PR QUEUE" .github/workflows/opencode-schedule.yml \
  && ok "scheduler prompt runs the issue/PR queue" || fail "scheduler prompt has no issue/PR queue step"
grep -q "pull-requests: write" .github/workflows/opencode-schedule.yml \
  && ok "workflow grants pull-requests: write" || fail "workflow lacks pull-requests: write"
test -f .github/workflows/opencode.yml \
  && ok "/oc workflow present" || fail "/oc workflow .github/workflows/opencode.yml missing"
grep -q "relay missing issues" tools/verify-arch-nexus.sh \
  && ok "verifier fails a relay without an issues: line" || fail "verify-arch-nexus.sh has no issues: gate"

#workflow-permission:tools-must-not-claim-workflows-are-unpushable
echo "== workflow permission narrative =="
if grep -rnE "workflows permission|OWNER TO APPLY|token cannot push workflows" tools/*.sh | grep -v "tools/check-fresh-install.sh"; then
  fail "stale workflow-permission narrative in tools/ - FULL_REPO_ACCESS_TOKEN carries Workflows write (quote a fresh rejection probe before claiming otherwise)"
else
  ok "no stale workflow-permission narrative in tools/"
fi

#aur-adopt-guard:no-auto-filed-staff-requests
echo "== no auto-filed AUR adoption requests =="
if grep -q "aur.archlinux.org adopt" tools/aur-push.sh; then
  fail "aur-push.sh auto-files adoption requests (ssh adopt carries no reason; staff reject them - owner web action only)"
else
  ok "aur-push.sh never files adoption requests"
fi

#prompt-parity:shared-rules-must-exist-in-both-workflow-prompts
echo "== workflow prompt parity =="
parity_bad=0
for needle in "WORKFLOW VALIDATION PASSED" "never cite a permission limit without quoting a fresh rejection probe" "github-actions[bot]"; do
  grep -Fq "$needle" .github/workflows/opencode-schedule.yml && grep -Fq "$needle" .github/workflows/opencode.yml \
    || { echo "FAIL prompt parity: '$needle' missing in a workflow prompt"; parity_bad=1; }
done
if [ "$parity_bad" -eq 0 ]; then
  ok "shared prompt rules present in both workflows"
else
  fail "workflow prompt parity (see above)"
fi

#cleanup-checkout-main:trigger-sha-verifier-quotes-a-stale-relay
echo "== cleanup job checks out main =="
if awk '/^  cleanup:/{f=1} f&&/ref: main/{print; exit}' .github/workflows/opencode-schedule.yml | grep -q "ref: main"; then
  ok "cleanup job checks out ref: main (verifier sees latest relay code)"
else
  fail "cleanup job does not checkout ref: main - trigger-SHA verifier misreports relay run_id (issues 5/6)"
fi

#readme-license:hand-maintained-readme-licence-drifts-from-pkgbuild
echo "== README license parity =="
python3 - <<'PY' || FAIL=1
import glob, re, sys
readme = open("README.md").read().splitlines()
bad = 0
for path in sorted(glob.glob("packages/*/PKGBUILD")):
    pkg = path.split("/")[1]
    m = re.search(r"^license=\(\s*'([^']+)'", open(path).read(), re.M)
    if not m or m.group(1).startswith("LicenseRef-"):
        continue
    lic = m.group(1)
    pat = re.compile(r"^\s+%s/(\s|$)" % re.escape(pkg))
    idx = next((i for i, l in enumerate(readme) if pat.match(l)), None)
    if idx is None:
        print("FAIL README has no entry for %s" % pkg)
        bad = 1
        continue
    block = [pat.sub("", readme[idx], count=1)]
    for l in readme[idx + 1:]:
        if not l.strip() or re.match(r"^\s{2}\S", l):
            break
        block.append(l)
    if not re.search(r"(?<![A-Za-z0-9.+-])%s(?![A-Za-z0-9.+-])" % re.escape(lic), " ".join(block)):
        print("FAIL README license for %s does not state %s (PKGBUILD license=)" % (pkg, lic))
        bad = 1
print("OK   README license strings match PKGBUILD license= entries" if not bad else "FAIL README license drift")
sys.exit(1 if bad else 0)
PY

echo "== launch smoke wired =="
test -x tools/launch-smoke.sh \
  && ok "tools/launch-smoke.sh present and executable" || fail "tools/launch-smoke.sh missing/not executable"
grep -q "launch-smoke" .github/workflows/opencode-schedule.yml \
  && ok "scheduler prompt runs launch-smoke" || fail "prompt does not run launch-smoke.sh"

if [ "$FAIL" -ne 0 ]; then
  echo "FRESH-INSTALL CHECK FAILED"
  exit 1
fi
echo "FRESH-INSTALL CHECK PASSED"
