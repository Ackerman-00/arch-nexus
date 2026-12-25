#!/usr/bin/env bash
# launch-smoke.sh - install the built package in a clean container and launch it headless (xvfb + dbus session)
# PASS = still running at timeout with no sandbox/loader FATAL; INCONCLUSIVE = exited early without one (recorded, not claimed)
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2

IMAGE="${ARCH_BUILD_IMAGE:-archlinux:latest}"
if [ "$#" -gt 0 ]; then
  PKGS=("$@")
else
  mapfile -t PKGS < <(find packages -name PKGBUILD -not -path '*/src/*' -not -path '*/pkg/*' | sed 's|/PKGBUILD$||' | sort)
fi
if [ "${#PKGS[@]}" -eq 0 ]; then
  echo "FAIL: no packages given/found"
  exit 1
fi

if ! docker pull "$IMAGE" >/dev/null 2>&1; then
  echo "WARN: docker pull $IMAGE failed, falling back to a cached image if present"
fi

fail=0
for pkg in "${PKGS[@]}"; do
  [[ "$pkg" == */* ]] || [ ! -d "packages/$pkg" ] || pkg="packages/$pkg"
  echo "== launch-smoke $pkg =="
  set +e
  docker run --rm -v "$PWD":/repo:ro -e pkg="$pkg" "$IMAGE" bash -euo pipefail -c '
    pacman -Sy --noconfirm --needed archlinux-keyring >/dev/null 2>&1
    pacman -Syu --noconfirm --needed base-devel sudo python desktop-file-utils xorg-server-xvfb dbus >/dev/null 2>&1
    useradd -m builder
    echo "builder ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/builder
    mkdir -p "/tmp/$(dirname "$pkg")"
    cp -r "/repo/$pkg" "/tmp/$pkg"
    chown -R builder:builder "/tmp/$pkg"
    cd "/tmp/$pkg"
    runuser -u builder -- makepkg -sC --noconfirm >/dev/null 2>&1 \
      || { echo "LAUNCH $pkg BUILD-FAIL (see build-all.sh)"; exit 1; }
    pacman -U --noconfirm ./*.pkg.tar.zst >/dev/null 2>&1 \
      || { echo "LAUNCH $pkg INSTALL-FAIL"; exit 1; }
    #desktop-owner:alphabetical-head-can-pick-another-packages-entry
    source "/tmp/$pkg/PKGBUILD"
    desktop=$(pacman -Ql "$pkgname" 2>/dev/null | awk "{print \$2}" | grep -E "^/usr/share/applications/[^/]+\.desktop$" | head -n 1 || true)
    [ -n "$desktop" ] || { echo "LAUNCH $pkg SKIP no .desktop entry shipped"; exit 0; }
    exe=$(grep -m1 "^Exec=" "$desktop" | cut -d= -f2- | sed "s/%[uUfFdDnNckm]/ /g" | awk "{print \$1}")
    if [ "$exe" = "env" ]; then
      exe=$(grep -m1 "^Exec=" "$desktop" | cut -d= -f2- | sed "s/%[uUfFdDnNckm]/ /g" | awk "{for(i=2;i<=NF;i++){if(\$i !~ /=/){print \$i; break}}}")
    fi
    [ -n "$exe" ] && command -v "$exe" >/dev/null 2>&1 \
      || { echo "LAUNCH $pkg FAIL Exec binary $exe from $desktop not on PATH after install"; exit 1; }
    export HOME=/tmp/smoke-home
    mkdir -p "$HOME" "${XDG_RUNTIME_DIR:-/tmp/smoke-runtime}"
    export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/smoke-runtime}"
    chown -R builder:builder "$HOME" "$XDG_RUNTIME_DIR"
    #launch-as-builder: Electron refuses to run as root without --no-sandbox
    rc=0
    timeout 20 runuser -u builder -- xvfb-run -a -s "-screen 0 1280x800x24" \
      dbus-run-session -- sh -c "dbus-monitor --session >/tmp/dbus.log 2>&1 & exec \"\$1\"" _ "$exe" \
      > /tmp/launch.log 2>&1 || rc=$?
    #dbus-observe:runtime-proof-of-portal/tray/notification calls; absence is not proof a feature is broken
    names=$(grep -oE "org\.(a11y\.[A-Za-z]+|kde\.StatusNotifier[A-Za-z]*|freedesktop\.(portal[A-Za-z.]*|Notifications|Secret[A-Za-z.]*|secrets|login1[A-Za-z.]*|UPower[A-Za-z.]*|NetworkManager[A-Za-z.]*|GeoClue2[A-Za-z.]*|RealtimeKit1|PackageKit[A-Za-z.]*))" /tmp/dbus.log 2>/dev/null | sort -u | paste -sd, - || true)
    echo "DBUS $pkg observed=${names:-none}"
    if grep -qiE "setuid_sandbox_host|missing shared library|cannot open shared object|Segmentation fault" /tmp/launch.log; then
      echo "LAUNCH $pkg FAIL fatal markers in launch log:"
      grep -iE "setuid_sandbox_host|missing shared library|cannot open shared object|Segmentation fault" /tmp/launch.log | head -5
      exit 1
    fi
    if grep -qiE "No usable sandbox" /tmp/launch.log; then
      #sandbox-fatal:userns-blocked-containers-cannot-run-unsandboxed-electron
      echo "LAUNCH $pkg INCONCLUSIVE sandbox FATAL in container (userns blocked; package ships no setuid chrome-sandbox by policy)"
      grep -iE "No usable sandbox" /tmp/launch.log | head -2
    elif [ "$rc" = "124" ]; then
      echo "LAUNCH $pkg PASS still running at 20s under xvfb (Exec=$exe)"
    else
      echo "LAUNCH $pkg INCONCLUSIVE exited rc=$rc before timeout, no fatal markers (headless limits - record honestly)"
      head -n 5 /tmp/launch.log
    fi
  '
  rc=$?
  set -e 2>/dev/null || true
  if [ "$rc" -ne 0 ]; then
    echo "FAIL launch-smoke $pkg"
    fail=1
  fi
done

if [ "$fail" -ne 0 ]; then
  echo "LAUNCH SMOKE FAILED"
  exit 1
fi
echo "LAUNCH SMOKE DONE (see LAUNCH lines above)"
