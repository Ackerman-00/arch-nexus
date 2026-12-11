---
name: python-tooling
description: Python tools in this repo (check-sources.py, check-payload-deps.py, hunt.py, workflow-valid.py) - stdlib-only, exit-code contracts. Use when writing or editing any tools/*.py.
---

# Python tooling (arch-nexus)

- Stdlib only. No dependencies, no pip installs at runtime; `build-all.sh`/CI must run every tool on a bare `python3`.
- Exit code is the verdict: 0 = pass, 1 = fail with a `FAIL:` line naming file and reason. Half-reported failures (exception swallowed into OK) are bugs - log the exception, never read as clean.
- Offline by default: `check-sources.py` and the comment/model sections of `check-fresh-install.sh` must work with no network. Live checks (`check-arch-news.sh`, hunt's upstream/models, verify's package index) are named live, time-bounded (`urlopen(timeout=…)` / `curl --max-time`), and degrade to a loud `WARN` + skip, never a hang.
- Paths are repo-relative from the repo root (`packages/*/PKGBUILD`); `cd` to `$(dirname)/..` like the shell tools, and accept explicit file arguments where the shell caller passes them (`check-sources.py <pkgbuild>`).
- Short `#topic` comments only (fedora rule). Docstrings state the contract (inputs, exit codes), not the history.
- New checkers join `tools/check-fresh-install.sh` or `tools/verify-arch-nexus.sh` in the same commit, with a negative case in mind: if it cannot fail, it is not a check.
