---
name: container-validation
description: Validate Arch packages in clean containers - build-all.sh, teardown.sh, fresh archlinux:latest pull. Use for every package build, teardown, or fresh-install proof.
---

# Container validation (Arch)

## The proof bar

- `bash tools/build-all.sh` is the only build proof: fresh `archlinux:latest` pull, `pacman -Syu`, non-root `builder`, `makepkg -sC`, then `desktop-file-validate` and the payload-deps proof inside the same container. Shellcheck, parses, and `--printsrcinfo` are not proof.
- `bash tools/teardown.sh` is the independent upstream proof: re-download each `source=()`, re-hash against the PKGBUILD, extract, read the internal version, list DT_NEEDED. A package can build while upstream silently changed the payload - teardown catches that.
- Never run `makepkg` as root on the host, and never build in a dirty tree: build-all copies `packages/<pkg>` into the container and builds the copy.

## Container rules

- Image floats: `archlinux:latest` pulled fresh every run (upstream rebuilds it daily). Never pin a tag or digest; `ARCH_BUILD_IMAGE` may override only with a floating latest of the same image.
- Non-root builder only (`runuser -u builder`); sudo inside the container is for `pacman` installs during setup, never for the build itself.
- Headless limits are stated, not hidden: GUI launch, tray, portals and audio cannot be proven in CI - record them `not-verifiable` with the reason in teardown rows, exactly as the relay already does.
- Save any changed container recipe as the relay `docker:` line and reuse it next run.
- Launch proof is `tools/launch-smoke.sh` (xvfb + dbus-run-session, 20s, still-running = PASS, sandbox/loader FATAL = FAIL, early exit = INCONCLUSIVE). No QEMU on hosted runners: `/dev/kvm` is undocumented/unsupported there and AWS-hosted runners show VM-entry failures (runner-images #15441, Dec 2026) - container + Xvfb is the Electron/Tauri-standard CI route.
