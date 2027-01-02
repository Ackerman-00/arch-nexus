#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2
FAIL=0

echo "== YAML parse =="
python3 - <<'PY' || FAIL=1
import glob, sys, yaml
for f in sorted(glob.glob(".github/workflows/*.yml")):
    try:
        yaml.safe_load(open(f))
        print(f"OK   {f}")
    except Exception as e:
        print(f"FAIL {f}: {e}")
        sys.exit(1)
PY

echo "== actionlint =="
AL_VERSION=1.7.12
AL_SHA256=8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8
al=$(command -v actionlint 2>/dev/null)
[ -n "$al" ] || { [ -x /tmp/opencode/actionlint ] && al=/tmp/opencode/actionlint; }
if [ -z "$al" ]; then
  mkdir -p /tmp/opencode
  url="https://github.com/rhysd/actionlint/releases/download/v${AL_VERSION}/actionlint_${AL_VERSION}_linux_amd64.tar.gz"
  if curl -fsSL --max-time 60 "$url" -o /tmp/opencode/actionlint.tgz \
    && echo "$AL_SHA256  /tmp/opencode/actionlint.tgz" | sha256sum -c --status \
    && tar -xzf /tmp/opencode/actionlint.tgz -C /tmp/opencode actionlint; then
    al=/tmp/opencode/actionlint
  fi
fi
if [ -n "$al" ]; then
  "$al" -shellcheck= -no-color .github/workflows/*.yml && echo "OK   actionlint clean" || FAIL=1
else
  echo "FAIL actionlint unavailable and its download failed - cannot prove workflow validity"
  FAIL=1
fi

echo "== secret-in-URL guard =="
if grep -nE 'x-access-token:\$?\{?|x-access-token:[a-z]' .github/workflows/*.yml; then
  echo "FAIL: workflow embeds a token in a remote URL - git prints the URL; use a credential helper"
  FAIL=1
else
  echo "OK   no token embedded in a workflow remote URL"
fi

echo "== secret-bearing trace guard =="
if grep -nE 'set[[:space:]]+-x|xtrace' .github/workflows/*.yml; then
  echo "FAIL: shell tracing in a workflow echoes expanded secrets into the log"
  FAIL=1
else
  echo "OK   no shell tracing in workflows"
fi

echo "== permission scopes =="
if python3 tools/workflow-valid.py .github/workflows/*.yml; then
  :
else
  FAIL=1
fi

echo "== keyless opencode auth =="
#keyless-opencode: stored credential hard-fails free models with reconnect error
if grep -rnE 'secrets\.OPENCODE_AUTH_JSON|opencode auth import' .github/workflows/; then
  echo "FAIL workflows must run keyless - no OPENCODE_AUTH_JSON import"
  FAIL=1
else
  echo "OK   no opencode credential import"
fi

echo "== docker refs float (latest only, never pinned) =="
if grep -rnE "(archlinux|nixos/nix|nixpkgs/nix[a-z-]*):[0-9]|@sha256:" .github/workflows/ AGENTS.md tools/build-all.sh tools/aur-push.sh 2>/dev/null; then
  echo "FAIL pinned docker image ref found - use a floating latest tag"
  FAIL=1
else
  echo "OK   no pinned docker refs"
fi

#prompt-heredoc:unquoted-heredoc-runs-backticks-as-commands-in-the-prompt
echo "== prompt heredoc backtick guard =="
python3 - <<'PY' || FAIL=1
import re, sys
lines = open(".github/workflows/opencode-schedule.yml").read().splitlines()
start = next((i for i, l in enumerate(lines) if 'PROMPT="$(cat <<EOF' in l), None)
end = next((i for i, l in enumerate(lines) if start is not None and i > start and l.strip() == "EOF"), None)
if start is None or end is None:
    print("FAIL cannot locate the scheduler PROMPT heredoc")
    sys.exit(1)
bad = [start + 2 + n for n, l in enumerate(lines[start + 1:end]) if re.search(r"(?<!\\)`", l)]
if bad:
    print("FAIL unescaped backticks in the prompt heredoc run as commands at line(s): %s" % ", ".join(map(str, bad)))
    sys.exit(1)
print("OK   scheduler prompt heredoc has no unescaped backticks")
PY

echo "== cascade errexit guard =="
#cascade-errexit:actions-bash-e-aborts-step-before-PIPESTATUS-retry-logic
python3 - <<'PY' || FAIL=1
import re, sys
bad = []
for path in (".github/workflows/opencode-schedule.yml", ".github/workflows/opencode.yml"):
    lines = open(path).read().splitlines()
    start = next((i for i, l in enumerate(lines) if l.strip() == "- name: Run opencode"), None)
    if start is None:
        bad.append("%s: no 'Run opencode' step" % path)
        continue
    block = []
    for l in lines[start + 1:]:
        if re.match(r"\s*- name: ", l):
            break
        block.append(l)
    pipe = next((n for n, l in enumerate(block) if "PIPESTATUS" in l), None)
    if pipe is None:
        bad.append("%s: Run opencode step captures no PIPESTATUS rc" % path)
        continue
    if not any(re.match(r"\s*set \+e\b", l) or re.match(r"\s*set \+o errexit\b", l) for l in block[:pipe]):
        bad.append("%s: PIPESTATUS handler lacks 'set +e' (Actions bash -e aborts first failure)" % path)
if bad:
    for b in bad:
        print("FAIL " + b)
    sys.exit(1)
print("OK   Run-opencode cascades disable errexit before capturing PIPESTATUS")
PY

#failure-diagnostic:failure-issue-must-carry-agent-log-tail-not-just-relay-mismatch
echo "== failure diagnostics guard =="
python3 - <<'PY' || FAIL=1
import sys
text = open(".github/workflows/opencode-schedule.yml").read()
if text.count("opencode-failure-tail.txt") < 3:
    print("FAIL opencode-schedule.yml does not write, upload and read opencode-failure-tail.txt")
    sys.exit(1)
if "actions/download-artifact@v7" not in text or "log_section" not in text:
    print("FAIL cleanup job does not fetch the agent log tail into the failure issue")
    sys.exit(1)
print("OK   failure issue carries the agent log tail")
PY

if [ "$FAIL" -ne 0 ]; then
  echo "WORKFLOW VALIDATION FAILED - do not push"
  exit 1
fi
echo "WORKFLOW VALIDATION PASSED"
