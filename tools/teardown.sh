#!/usr/bin/env bash
# teardown.sh - independent upstream proof per package: download, hash, extract, version, DT_NEEDED
# distfile[0] is the payload every recipe here ships; makepkg doing the same steps is not proof
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2

IMAGE="${ARCH_BUILD_IMAGE:-archlinux:latest}"
mapfile -t PKGS < <(find packages -name PKGBUILD -not -path '*/src/*' -not -path '*/pkg/*' | sed 's|/PKGBUILD$||' | sort)
if [ "${#PKGS[@]}" -eq 0 ]; then
  echo "FAIL: no PKGBUILDs found under packages/"
  exit 1
fi

if ! docker pull "$IMAGE" >/dev/null 2>&1; then
  echo "WARN: docker pull $IMAGE failed, falling back to a cached image if present"
fi

fail=0
for pkg in "${PKGS[@]}"; do
  echo "== teardown $pkg =="
  if docker run --rm -v "$PWD":/repo:ro -e pkg="$pkg" "$IMAGE" bash -euo pipefail -c '
    pacman -Sy --noconfirm --needed base-devel curl file desktop-file-utils xz zstd >/dev/null 2>&1
    source "/repo/$pkg/PKGBUILD"
    src_url=${source[0]##*::}
    work=$(mktemp -d)
    cd "$work"
    for i in "${!source[@]}"; do
      url=${source[$i]##*::}
      if [ "$i" = 0 ]; then file=distfile; else file="source-$i"; fi
      curl -fsSL -o "$file" "$url"
      printf "%s  %s\n" "${sha256sums[$i]}" "$file" | sha256sum -c --status \
        || { echo "FAIL $pkgname: $file sha256 does not match PKGBUILD"; exit 1; }
    done
    internal=""
    magic=$(dd if=distfile bs=1 skip=8 count=2 2>/dev/null | od -An -tx1 | tr -d " \n")
    if [ "$magic" = "4149" ]; then
      chmod +x distfile
      ./distfile --appimage-extract >/dev/null 2>&1
      internal=$(sed -n "s/^X-AppImage-Version=//p" squashfs-root/*.desktop 2>/dev/null | head -n 1)
      [ -n "$internal" ] || { echo "FAIL $pkgname: no X-AppImage-Version in payload desktop entry"; exit 1; }
      [ "$internal" = "$pkgver" ] || { echo "FAIL $pkgname: payload is $internal but PKGBUILD pkgver is $pkgver"; exit 1; }
      for d in squashfs-root/*.desktop; do [ -f "$d" ] && desktop-file-validate "$d"; done
      echo "DT_NEEDED union (evidence):"
      find squashfs-root -type f -print0 | while IFS= read -r -d "" f; do readelf -d "$f" 2>/dev/null; done \
        | grep -oE "NEEDED.*\\[[^]]+\\]" | sort -u | head -n 40 || true
    fi
    case "$src_url" in
      *.deb)
        mkdir -p deb-extract deb-control deb-data
        ar x --output deb-extract distfile
        for c in deb-extract/control.tar.*; do tar -xf "$c" -C deb-control; done
        for c in deb-extract/data.tar.*; do tar -xf "$c" -C deb-data; done
        internal=$(sed -n "s/^Version:[[:space:]]*//p" deb-control/control 2>/dev/null | head -n 1)
        [ -n "$internal" ] || { echo "FAIL $pkgname: no Version in deb control"; exit 1; }
        [ "$internal" = "$pkgver" ] || { echo "FAIL $pkgname: payload is $internal but PKGBUILD pkgver is $pkgver"; exit 1; }
        for d in deb-data/usr/share/applications/*.desktop; do [ -f "$d" ] && desktop-file-validate "$d"; done
        echo "DT_NEEDED union (evidence):"
        find deb-data -type f -print0 | while IFS= read -r -d "" f; do readelf -d "$f" 2>/dev/null; done \
          | grep -oE "NEEDED.*\\[[^]]+\\]" | sort -u | head -n 40 || true
        ;;
      *.tar.gz|*.tgz|*.tar.xz|*.tar.bz2|*.tar.zst|*.tar)
        #tarball-internal:top-dir-must-carry-pkgver-not-assumed
        listing=$(tar -tf distfile 2>/dev/null)
        top=$(printf "%s\n" "$listing" | sed -n "1p" | cut -d/ -f1)
        internal=$(printf "%s" "$top" | grep -oE -m 1 "[0-9]+\.[0-9]+(\.[0-9]+)*")
        [ -n "$internal" ] || { echo "FAIL $pkgname: no version in tarball top dir $top"; exit 1; }
        [ "$internal" = "$pkgver" ] || { echo "FAIL $pkgname: payload is $internal but PKGBUILD pkgver is $pkgver"; exit 1; }
        ;;
    esac
    [ -n "$internal" ] || { echo "FAIL $pkgname: no internal-version proof for this distfile type"; exit 1; }
    echo "TEARDOWN $pkgname PASS pkgver=$pkgver sha256=OK internal=$internal"
  '; then
    echo "OK   teardown $pkg"
  else
    echo "FAIL teardown $pkg"
    fail=1
  fi
done

if [ "$fail" -ne 0 ]; then
  echo "TEARDOWN FAILED"
  exit 1
fi
echo "ALL TEARDOWNS PASS (${#PKGS[@]} packages)"
