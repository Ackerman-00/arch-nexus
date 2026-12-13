---
name: security-audit
description: Audit an Arch package or this repo's automation for supply-chain and secret exposure - source integrity, payload teardown, AUR/token scoping. Use when a source URL or checksum changes, a new package is added, or before publishing anything.
---

# Security audit (Arch)

## Package supply chain

- `source=()` URLs are the trust root: vendor distfile URLs only, `https` only, and `sha256sums` hashed from the file actually downloaded (`tools/teardown.sh` re-verifies independently of makepkg). A changed hash with no version change is a finding, not a bump.
- Teardown before trusting: extract the payload, read its desktop entry/wrapper/strings, list DT_NEEDED and by-name loads. A payload that phones home, self-updates around the package manager, or ships setuid helpers beyond the Electron sandbox case is a defect to record, not paper over.
- License must be an SPDX id or `LicenseRef-*` with the reasoning in `package()` (`verify-arch-nexus.sh` fails bare `custom`).
- `options=('!strip')` only when stripping demonstrably breaks the prebuilt payload - say so in the evidence header.

## Automation secrets

- Two credential scopes exist and never mix: the agent step (`FULL_REPO_ACCESS_TOKEN` env var, resolved from the stored `REPO_FULL_ACCESS_TOKEN`/`FULL_REPO_ACCESS_TOKEN` secret or `GITHUB_TOKEN`), the AUR push step (`AUR_SSH_PRIVATE_KEY`, `AUR_USERNAME`). The agent step must never read, print, or log the AUR secrets; the AUR step never runs agent code.
- Never embed tokens in remote URLs (git prints URLs) - credential helpers only (`check-workflows.sh` guards this). Never `set -x` in a workflow step.
- Relay lines, commits and logs carry versions and hashes only - never a token, key, or environment dump. Redact captured output before quoting it.
- Publish path is one-way by design: agent pushes to `main`, the token-scoped step pushes to AUR. Any change that widens what the agent step can reach is a security finding until proven necessary.

## Before publishing

- `bash tools/check-fresh-install.sh` + `bash tools/check-workflows.sh` green.
- sha256 in the PKGBUILD matches the distfile on the vendor URL *today* (teardown), not the copy in `src/`.
