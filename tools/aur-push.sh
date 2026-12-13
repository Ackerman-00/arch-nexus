#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2

: "${AUR_SSH_PRIVATE_KEY:?AUR_SSH_PRIVATE_KEY is required}"
: "${AUR_USERNAME:?AUR_USERNAME is required}"
AUR_EMAIL="${AUR_EMAIL:-${AUR_USERNAME}@users.noreply.github.com}"
IMAGE="${ARCH_BUILD_IMAGE:-archlinux:latest}"

if [ "$#" -eq 0 ]; then
  echo "no package directories given"
  exit 0
fi

git fetch -q origin main || true
#scheduled-path:agent-already-pushed-so-head-is-ancestor-of-origin-main
if git merge-base --is-ancestor HEAD origin/main 2>/dev/null; then
  : # bump already on GitHub (scheduled workflow: the agent pushed it during the run)
elif git merge-base --is-ancestor origin/main HEAD 2>/dev/null; then
  echo "HEAD is ahead of origin/main - pushing the bump to GitHub first"
  gh_token="${REPO_FULL_ACCESS_TOKEN:-${FULL_REPO_ACCESS_TOKEN:-}}"
  if [ -z "$gh_token" ]; then
    echo "FAIL: no GitHub token (REPO_FULL_ACCESS_TOKEN/FULL_REPO_ACCESS_TOKEN) - cannot publish the bump"
    exit 1
  fi
  export REPO_FULL_ACCESS_TOKEN="$gh_token"
  origin_path="$(git remote get-url origin | sed 's#^https://github.com/##; s#^git@github.com:##; s#\.git$##')"
  git -c credential.helper='!f() { echo username=x-access-token; echo "password=${REPO_FULL_ACCESS_TOKEN}"; }; f' \
    push "https://github.com/${origin_path}.git" HEAD:main
else
  echo "FAIL: HEAD and origin/main have diverged - refusing to push the bump"
  exit 1
fi

mkdir -p ~/.ssh
ssh-keyscan aur.archlinux.org >> ~/.ssh/known_hosts 2>/dev/null || true
umask 077
printf '%s\n' "$AUR_SSH_PRIVATE_KEY" > ~/.ssh/aur_key
cat > ~/.ssh/config <<SSHEOF
Host aur.archlinux.org
    IdentityFile ~/.ssh/aur_key
    User aur
SSHEOF
chmod 600 ~/.ssh/aur_key ~/.ssh/config

docker pull "$IMAGE" >/dev/null 2>&1 || echo "WARN: docker pull failed, hoping for a cached image"

rc=0
for dir in "$@"; do
  pkgbuild="$dir/PKGBUILD"
  if [ ! -f "$pkgbuild" ]; then
    echo "skip $dir: no PKGBUILD"
    continue
  fi
  if ! python3 tools/check-sources.py "$pkgbuild"; then
    echo "FAIL: $dir source/sha256sums mismatch - not publishing it"
    rc=1
    continue
  fi
  pkgname=$(grep -m1 '^pkgname=' "$pkgbuild" | sed 's/^pkgname=//' | tr -d "\"'")
  pkgver=$(grep -m1 '^pkgver=' "$pkgbuild" | sed 's/^pkgver=//' | tr -d "\"'")
  pkgrel=$(grep -m1 '^pkgrel=' "$pkgbuild" | sed 's/^pkgrel=//' | tr -d "\"'" | sed 's/[^0-9.].*//')
  fullver="${pkgver}-${pkgrel:-1}"
  declared=$(bash -c 'source "$1" >/dev/null 2>&1; printf "%s-%s" "$pkgver" "$pkgrel"' _ "$pkgbuild")
  if [ "$fullver" != "$declared" ]; then
    echo "FAIL: parsed version $fullver but $pkgbuild declares $declared"
    rc=1
    continue
  fi
  echo "== $pkgname $fullver =="

  rpc=$(curl -fsS --max-time 20 "https://aur.archlinux.org/rpc/v5/info?arg%5B%5D=${pkgname}" \
    | python3 -c "import sys,json; r=json.load(sys.stdin).get('results',[]); print((r[0]['Version']+'|'+(r[0].get('Maintainer') or '')) if r else '|')" 2>/dev/null || echo "|")
  aur_ver=${rpc%%|*}
  aur_maintainer=${rpc#*|}
  if [ "$aur_ver" = "$fullver" ]; then
    echo "AUR already at $fullver - nothing to push"
    continue
  fi
  #aur-orphan:maintainer-none-needs-owner-web-action-not-a-push-attempt
  if [ -n "$aur_ver" ] && [ -z "$aur_maintainer" ]; then
    echo "FAIL: ${pkgname} is orphaned on AUR (maintainer none) - owner action required via aurweb (adoption/deletion request with a reason); skipping push attempt"
    rc=1
    continue
  fi
  if [ -n "$aur_ver" ]; then
    echo "AUR has $aur_ver, pushing $fullver"
  else
    echo "not on AUR yet, pushing $fullver"
  fi

  work=$(mktemp -d)
  if ! git clone -q "ssh://aur@aur.archlinux.org/${pkgname}.git" "$work"; then
    echo "FAIL: cannot clone ${pkgname}.git from AUR"
    rm -rf "$work"
    rc=1
    continue
  fi
  cp "$pkgbuild" "$work/"
  for f in "$dir"/*; do
    [ -f "$f" ] || continue
    case "$(basename "$f")" in PKGBUILD|*.pkg.tar.*|.SRCINFO) continue;; esac
    cp "$f" "$work/"
  done
  for f in "$dir"/*.install "$dir"/*.patch "$dir"/*.diff; do
    [ -f "$f" ] && cp "$f" "$work/"
  done
  missing=0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    [ -f "$dir/$f" ] || { echo "FAIL: local source $f missing in $dir"; missing=1; break; }
    cp "$dir/$f" "$work/"
  done < <(cd "$dir" && bash -c 'source PKGBUILD >/dev/null 2>&1; printf "%s\n" "${source[@]}"' \
    | sed 's|^[^:]*::||' | grep -vE '^[a-zA-Z][a-zA-Z0-9+.-]*://')
  if [ "$missing" -ne 0 ]; then
    rm -rf "$work"
    rc=1
    continue
  fi

  if ( set -e
    cd "$work"
    rm -f .SRCINFO
    docker run --rm -v "$work:/work" "$IMAGE" bash -c \
      'mkdir -p /tmp/build && cp /work/PKGBUILD /tmp/build/ && chown -R nobody: /tmp/build && cd /tmp/build && runuser -u nobody -- makepkg --printsrcinfo > /work/.SRCINFO' \
      || true
    git config user.name "$AUR_USERNAME"
    git config user.email "$AUR_EMAIL"
    git add -A
    if [ -s .SRCINFO ]; then
      git add -f .SRCINFO
      echo "generated .SRCINFO"
    else
      echo "FAIL: .SRCINFO empty - AUR metadata would not refresh"
      exit 1
    fi
    if git diff --cached --quiet; then
      echo "no AUR-side changes to push"
      exit 0
    fi
    git commit -q -m "Update to ${fullver}"
    #aur-owner-action:adoption/deletion requests are staff-evaluated web actions, never auto-filed
    if ! push_out=$(git push origin HEAD 2>&1); then
      case "$push_out" in
        *"was deleted; pushing does not restore it"*|*"is orphaned"*)
          echo "$push_out"
          echo "FAIL: ${pkgname} needs owner action on aurweb (restore/adopt or deletion request filed via the web UI with a reason) - scheduler does not file staff-evaluated requests"
          exit 1
          ;;
        *) echo "$push_out"; exit 1 ;;
      esac
    fi
  ); then
    echo "pushed $pkgname $fullver to AUR"
  else
    echo "FAIL: AUR push of $pkgname $fullver failed"
    rc=1
  fi
  rm -rf "$work"
done
if [ "$rc" -ne 0 ]; then
  echo "AUR PUSH INCOMPLETE"
  exit 1
fi
echo "AUR PUSH DONE"
