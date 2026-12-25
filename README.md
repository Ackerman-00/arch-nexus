# arch-nexus

Arch Linux packaging repo: every directory under `packages/` with a
`PKGBUILD` is a package maintained here and published to the AUR by the
scheduler workflow (the agent step never touches AUR credentials).

```
packages/
  freebuff-desktop-bin/
                       Freebuff desktop (MIT, Electron), repacked from the
                       upstream amd64 deb under /opt with a freebuff-desktop
                       launcher (the freebuff name stays with the CLI);
                       AUR: freebuff-desktop-bin
  hatter-icon-theme-bin/
                       Hatter rounded-square icon theme (GPL-3.0-or-later),
                       built with build.sh from the upstream source tarball
                       (base + colour + Yaru variants); AUR: hatter-icon-theme-bin
  hermes-conduit-desktop/
                       Conduit desktop client for Hermes Agent (MIT,
                       Electron), repacked from the upstream amd64 deb
                       under /opt with a hermes-conduit-desktop launcher;
                       AUR: hermes-conduit-desktop
  nimbra-bin/          Nimbra mail client (GPL-3.0-or-later), repacked from
                       the upstream amd64 deb; AUR: nimbra-bin
  openchamber-desktop-bin/
                       OpenChamber desktop (MIT, Electron), repacked from
                       the upstream amd64 deb under /opt with an
                       openchamber-desktop launcher (the openchamber name
                       stays with the @openchamber/web CLI);
                       AUR: openchamber-desktop-bin
  rootapp-bin/         Root App (proprietary Discord alternative), repacked
                       from the upstream AppImage; AUR: rootapp-bin
tools/                 build-all (clean archlinux:latest container proof),
                       aur-push (token-scoped, workflow only), checks
.opencode/skills/      scheduler skills (arch-package-update, pkgbuild-style, …)
.github/workflows/     opencode-schedule: the autonomous maintainer (packages,
                       issue/PR queue, AUR publish); opencode.yml: /oc on issues/PRs
```

## Build

```sh
bash tools/build-all.sh        # every package, clean archlinux:latest container
cd packages/rootapp-bin && makepkg -si   # local install from one package
```

## Checks

```sh
bash tools/check-fresh-install.sh   # static invariants (sources, pins, news URL)
bash tools/check-arch-news.sh       # live Arch news (rolling-release protocol)
bash tools/check-workflows.sh       # workflow validity before pushing workflow edits
bash tools/verify-arch-nexus.sh     # relay evidence gate (RUN_ID=<run> in CI)
```

Publishing: the agent pushes bumps to `main`; the workflow's token-scoped
step then runs `tools/aur-push.sh`, which regenerates `.SRCINFO` and pushes
to `aur.archlinux.org`. `.SRCINFO` is never committed here.

Layout, evidence rules (`depends` re-derived from the payload), relay
format, and the continuous-improvement loop live in `AGENTS.md`.
