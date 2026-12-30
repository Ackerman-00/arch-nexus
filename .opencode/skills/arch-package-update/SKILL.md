---
name: arch-package-update
description: Update the personal Arch packages in this repo (every directory under packages/ with a PKGBUILD, e.g. packages/rootapp-bin) to the latest upstream release - new pkgver/pkgrel, fresh sha256sums, build, commit. Use whenever checking for or applying a package update. Never push to the AUR from the agent step.
---

# Update personal Arch packages

A `PKGBUILD` with a fixed `pkgver` and `sha256sums` never changes by itself. You must edit them yourself. This is possible. Never report "cannot".

## 1. Find the packages

- `find packages -name PKGBUILD` and read each one.
- Write a list: name, current pkgver-pkgrel, upstream source (distfile URL / GitHub repo).
- Known:
  - `packages/rootapp-bin` (AppImage from installer.rootapp.com, no GitHub release feed - the version comes from `X-AppImage-Version` inside the AppImage's `.desktop`, which `prepare()` also verifies against `pkgver`).
  - `packages/nimbra-bin` (GitHub nimbra-mail/desktop releases, amd64 deb; `prepare()` tar-extracts the deb and verifies the control Version against `pkgver`).
  - `packages/hatter-icon-theme-bin` (GitHub Mibea/Hatter tag-only releases `V<ver>`, source tarball; `build()` runs upstream `build.sh --all` (needs `rsync` makedepend) and `package()` drops the dev helper + icon caches the pacman hook regenerates). Mirrors `hatter-icon-theme.spec` in fedora-nexus.
  - `packages/openchamber-desktop-bin` (GitHub openchamber/openchamber releases, linux-amd64 deb plus the upstream LICENSE at the same tag; `prepare()` verifies the deb control Version and patchelf-fixes RUNPATHs under `resources/app.asar.unpacked`).
  - `packages/freebuff-desktop-bin` (GitHub CodebuffAI/codebuff-community `freebuff-desktop-v<ver>` tags - the repo's generic latest tag is a different product line - linux-amd64 deb plus the upstream LICENSE at the same tag; `prepare()` verifies the deb control Version). Deb members are extracted by wildcard (`control.tar.*`/`data.tar.*`): upstream compression varies (xz vs gz).
  - `packages/hermes-conduit-desktop` (GitHub kaishi00/hermes-conduit-desktop releases `v<ver>`, upstream asset `Conduit-linux-amd64.deb` plus the upstream LICENSE at the same tag; `prepare()` verifies the deb control Version, exactly one .desktop entry, the executable under opt/*/ and a hicolor icon).

## 2. Update each package. Use the first method that works.
   - Re-derive `license=` from the payload itself (deb `copyright`/AppImage desktop/tarball `COPYING`/metainfo `project_license`), never carry the old line forward unverified; an SPDX mismatch is a packaging bug.

A. GitHub release upstream: latest stable tag with
   `gh api repos/OWNER/REPO/releases/latest --jq .tag_name` (strip a leading `v`; ignore drafts and prereleases). Same as current pkgver: stop, nothing to do.
   - Exception: `freebuff-desktop-v*` tags are all published with GitHub's `prerelease=true` flag (the stable desktop line); `/releases/latest` names the other product line. Take the highest version from `repos/CodebuffAI/codebuff-community/git/matching-refs/tags/freebuff-desktop-v` instead.

B. Distrofile-only upstream (no release API): download the distfile to a temp dir
   (`curl -fsSL -o`), and if it is an AppImage run `--appimage-extract` and read
   `X-AppImage-Version=` from the extracted `.desktop`.

C. Then, always:
1. Build the new distfile URL from the pattern already in `source=()`.
2. `sha256sum` the file you actually downloaded. Paste it into `sha256sums=()`. Never guess a hash.
3. Version rules: new upstream version -> `pkgver=` changes and `pkgrel=1`; packaging-only change (deps, install logic, desktop file) -> same `pkgver`, `pkgrel` +1.
4. Edit with the `edit` tool. Never invent a version.

## 3. Verify

- `bash tools/build-all.sh` - every package you changed must build in the clean container. Nothing weaker counts.
- If cheap, run the installed binary with `--version` inside the container.

## 4. Commit

One commit per package: `chore: <name> <old> -> <new>`.

## 5. Failure

- 3 tries per package. Then `git checkout -- <file>`, add `skipped: <name> <short reason>` to `.opencode-relay.md`, go on with the next package. One broken package never blocks the others.
- Upstream renamed its release asset: list assets with `gh api repos/OWNER/REPO/releases/latest --jq '.assets[].name'` and fix the `source=()` pattern.

## 6. Report and publish

- Add `updated: <name> <old> -> <new>` per package to `.opencode-relay.md`.
- Never push to the AUR yourself: this step has no AUR credentials. After you push the bump to `main`, the scheduler's token-scoped AUR step (`tools/aur-push.sh`) publishes it live.
