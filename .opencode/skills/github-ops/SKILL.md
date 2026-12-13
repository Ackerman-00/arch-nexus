---
name: github-ops
description: GitHub operations inside this repo's token-scoped automation - commits, pushes, issues, workflow edits. Use for any git/gh action beyond a local read.
---

# GitHub ops (arch-nexus)

## Identities and scopes

- Commits as `github-actions[bot]` (workflow env sets it). Never invent an identity, never add Co-Authored-By/Signed-off-by trailers.
- Agent step credential resolves `FULL_REPO_ACCESS_TOKEN || REPO_FULL_ACCESS_TOKEN || GITHUB_TOKEN` (the stored repository secret is `REPO_FULL_ACCESS_TOKEN` — same PAT fedora-nexus uses; push + gh). The AUR push step's secrets (`AUR_SSH_PRIVATE_KEY`, `AUR_USERNAME`) are never available to, or printed by, the agent step.
- Never print, log, echo, commit or paste any token or environment variable. Never run `env`, `printenv`, or `git config --list`.

## Workflow edits

- Any change under `.github/workflows/` requires `bash tools/check-workflows.sh` printing `WORKFLOW VALIDATION PASSED` before push. A workflow GitHub rejects kills every scheduled run silently - validity is proven locally, never assumed.
- Permission scopes come from `tools/workflow-valid.py` + `tools/permissions-schema.json` (actionlint's key list, schema values). Never add a scope to make a step pass without proving the step needs it.
- Keep the relay checkpoint step working: it pushes `.opencode-relay.md` by plumbing (`commit-tree`) so a crashed run still leaves evidence on `main`.

## Operating rules

- `git fetch origin` before build decisions; reconcile commits that landed on `main` mid-run (rebase, verify, never discard or revert silently).
- One concern per commit; packaging bumps are `chore: <name> <old> -> <new>`.
- Issues/PRs: the queue is yours every run (AGENTS.md "Issue and PR queue") - read the full thread before acting; comment once per run with the verdict; close or merge only with evidence pasted (build output, checksums, teardown rows). Workflow files are yours to push with `FULL_REPO_ACCESS_TOKEN` after `check-workflows.sh` PASSED - never cite the old token limitation without a fresh rejection probe.
- Never push to `aur.archlinux.org` yourself - no AUR credentials exist in the agent step, by design.
