#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2
RUN_ID="${RUN_ID:-}"
RELAY=".opencode-relay.md"
echo "----- VERIFICATION REPORT -----"
[[ -f "$RELAY" ]] || { echo "FAIL: missing relay file"; exit 1; }
[[ -n "$RUN_ID" ]] || { echo "FAIL: RUN_ID not set"; exit 1; }
#stale-checkout:cleanup-job-checks-out-trigger-sha-not-latest-main
if ! grep -qx "run_id: $RUN_ID" "$RELAY"; then
  git fetch -q origin main 2>/dev/null || true
  if git show origin/main:.opencode-relay.md > .relay-origin.tmp 2>/dev/null && grep -qx "run_id: $RUN_ID" .relay-origin.tmp; then
    echo "PASS: relay run_id from origin/main (stale checkout guard)"
    RELAY=".relay-origin.tmp"
    trap 'rm -f .relay-origin.tmp' EXIT
  else
    rm -f .relay-origin.tmp
    echo "FAIL: relay run_id mismatch"; exit 1
  fi
fi
grep -qix "status: complete" "$RELAY" || { echo "FAIL: relay status not complete"; exit 1; }
grep -qx "verified: bash tools/build-all.sh" "$RELAY" || { echo "FAIL: relay has no verified build line"; exit 1; }
echo "PASS: relay run_id, status and verified line"
grep -qiE "^improve:" "$RELAY" || { echo "FAIL: relay missing improve: line (continuous improvement pass is mandatory)"; exit 1; }
grep -qiE "^why:" "$RELAY" || { echo "FAIL: relay missing why: line"; exit 1; }
grep -qiE "^skills:" "$RELAY" || { echo "FAIL: relay missing skills: line (skills audit is mandatory)"; exit 1; }
grep -qiE "^smoke:" "$RELAY" || { echo "FAIL: relay missing smoke: lines (post-build smoke is mandatory)"; exit 1; }
grep -qiE "^issues:" "$RELAY" || { echo "FAIL: relay missing issues: line (issue/PR queue review is mandatory)"; exit 1; }
echo "PASS: relay improve/why/skills/smoke/issues lines"
grep -qiE "^websearch: [0-9]{4}-[0-9]{2}-[0-9]{2} .*https?://" "$RELAY" || { echo "FAIL: relay missing dated websearch: line with a source URL"; exit 1; }
hunt_n=$(grep -ciE "^hunt:" "$RELAY" || true)
[ "$hunt_n" -ge 3 ] || { echo "FAIL: relay needs >=3 hunt: lines, found $hunt_n"; exit 1; }
for pkgbuild in packages/*/PKGBUILD; do
  pkgname=$(grep -m1 '^pkgname=' "$pkgbuild" | sed 's/^pkgname=//' | tr -d "\"'")
  grep -q "^teardown $pkgname |" "$RELAY" || { echo "FAIL: relay missing teardown row for $pkgname"; exit 1; }
  grep -q "TEARDOWN $pkgname PASS" "$RELAY" || { echo "FAIL: relay missing TEARDOWN $pkgname PASS token (run tools/teardown.sh and quote it)"; exit 1; }
done
echo "PASS: relay websearch/hunt/teardown lines"
#issue-queue:every-open-issue-and-pr-named-in-the-relay
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  queue_nums=$( (gh issue list --state open --limit 100 --json number --jq '.[].number' 2>/dev/null; gh pr list --state open --limit 100 --json number --jq '.[].number' 2>/dev/null) || true )
  for n in $queue_nums; do
    grep -qE "#${n}([^0-9]|$)" "$RELAY" || { echo "FAIL: relay issues: line does not mention open #$n (queue it, comment the verdict, name it in the relay)"; exit 1; }
  done
  echo "OK   issue/PR queue: every open number named in the relay"
else
  echo "WARN: gh unavailable or unauthenticated - issue/PR queue not re-checked"
fi
bash tools/check-fresh-install.sh || exit 1
bash tools/check-skills.sh

feed=$(grep -rhoE 'https://archlinux\.org/[a-z/-]*news[a-z/]*' AGENTS.md | head -n 1)
[ -n "$feed" ] || { echo "FAIL: AGENTS.md names no archlinux.org news feed"; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 "$feed" 2>/dev/null || echo 000)
if [ "$code" = "404" ]; then
  echo "FAIL: $feed returns 404"
  exit 1
fi
echo "OK   news feed $feed (HTTP $code)"

for feed in $(grep -rhoE 'https://archlinux\.org/[a-z/-]*news[a-z/]*' .github/workflows/*.yml 2>/dev/null | sort -u || true); do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 "$feed" 2>/dev/null || echo 000)
  if [ "$code" = "404" ]; then
    echo "WARN: workflow URL $feed returns 404 (fix in the same run after check-workflows.sh PASSED; AGENTS.md is authoritative)"
    continue
  fi
  echo "OK   workflow URL $feed (HTTP $code)"
done

if grep -HE "^license=\(.*'custom'[,)]" packages/*/PKGBUILD; then
  echo "FAIL: bare 'custom' license is not an SPDX identifier (use LicenseRef-*)"
  exit 1
fi
if grep -HnE "^[[:space:]]*(error|warning|msg|msg2|plain)[[:space:]]" packages/*/PKGBUILD; then
  echo "FAIL: PKGBUILD calls an internal makepkg message helper"
  exit 1
fi
echo "OK   PKGBUILD license ids and message helpers"

python3 tools/check-sources.py || exit 1
python3 tools/check-dep-floors.py || exit 1

python3 - <<'PYD'
import glob, re, sys, tarfile, urllib.request

URL = "https://geo.mirror.pkgbuild.com/%s/os/x86_64/%s.files"
ships = {}
fetched = set()
for repo in ("core", "extra"):
    try:
        with urllib.request.urlopen(URL % (repo, repo), timeout=180) as r:
            tf = tarfile.open(fileobj=r, mode="r|gz")
            for m in tf:
                if not m.name.endswith("/files"):
                    continue
                pkg = re.sub(r"-[^-]+-[^-]+$", "", m.name.split("/")[0])
                fh = tf.extractfile(m)
                in_files = False
                count = 0
                for line in fh:
                    if line.strip() == b"%FILES%":
                        in_files = True
                        continue
                    if line.startswith(b"%"):
                        in_files = False
                    elif in_files and line.strip():
                        count += 1
                ships[pkg] = count
        fetched.add(repo)
    except Exception as exc:
        print("WARN: %s.files unavailable (%s)" % (repo, exc))

if len(fetched) < 2:
    print("WARN: live package index incomplete - depends not re-checked")
    sys.exit(0)

def array_block(text, name):
    m = re.search(r"^%s=\(" % name, text, re.M)
    if not m:
        return None
    depth = 0
    for i in range(m.end() - 1, len(text)):
        if text[i] == '(':
            depth += 1
        elif text[i] == ')':
            depth -= 1
            if depth == 0:
                return text[m.end():i]
    return None

bad = 0
for path in sorted(glob.glob("packages/*/PKGBUILD")):
    text = open(path).read()
    names = set()
    for array in ("depends", "optdepends"):
        block = array_block(text, array)
        if not block:
            continue
        for dep in re.findall(r"'([^']+)'", block):
            name = re.split(r"[<>=:]", dep)[0].strip()
            names.add(name)
            if name not in ships:
                print("FAIL %s: %s %s is not in core or extra" % (path, array, name))
                bad = 1
            elif ships[name] == 0:
                print("FAIL %s: %s %s ships no files - list the real provider" % (path, array, name))
                bad = 1
    backends = sorted(n for n in names if n.startswith("xdg-desktop-portal-"))
    if backends and "xdg-desktop-portal" not in names:
        print("FAIL %s: %s declared without the xdg-desktop-portal service they plug into" % (path, " ".join(backends)))
        bad = 1
    if any(n in ("openssl", "curl", "nss") or n.startswith("openssl-") for n in names) and not any(n.startswith("ca-certificates") for n in names):
        print("FAIL %s: openssl/curl/nss without a ca-certificates package - TLS trust anchors are data, not a soname" % path)
        bad = 1
if bad:
    sys.exit(1)
print("OK   depends and optdepends resolve to non-empty core/extra packages")
PYD
