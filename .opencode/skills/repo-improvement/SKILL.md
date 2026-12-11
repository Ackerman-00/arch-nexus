---
name: repo-improvement
description: The continuous-improvement pass - hunt dead or stale packaging, prompts, tools and skills after maintenance is done, land one improvement per run. Use in the improvement step of every scheduled run.
---

# Repo improvement (continuous loop)

Every run ends with this pass, after verify passes and before committing: maintain → verify → improve → re-verify → relay. A run that only treads water fails verification (`improve:`/`why:` relay lines are mandatory).

## Hunt list (evidence first)

- Dead `optdepends`/`depends` the payload never references (prove with payload strings/DT_NEEDED, never by taste).
- Stale pins: upstream versions behind (live check), mirror-skill pins behind upstream, news items not yet applied.
- Duplicated packaging logic across recipes that should be one helper (or the reverse: one helper hiding per-package evidence).
- Prompt/AGENTS/workflow/tools flaws you hit this run - fix forward in the same run, never defer.
- Oversized or noisy files (generated trees, stale docs) that grep proves unreferenced.

## Rules

- Removal needs proof: payload strings, grep for references, or a failing check. One concern per commit; re-run `build-all.sh` after removals.
- Never remove a dependency, skill or package on suspicion. Never weaken a check to make a run pass - fix the check only when it proves false-positive, with the probe pasted.
- Record `why: <subject> - source: <url or commit>` and `improve: <landed change>` (or `improve: 0 - <hunted with commands, why nothing qualified>`), plus a `removed:` line per removal.
