---
name: senior-review
description: Peak-quality, no-slop engineering rules for every change in this repo - smallest correct diff, no invented or guessed dependencies, short-label comments only, self-review before commit. Use on every change, before every commit.
---

# Senior review, no slop

## Before writing

- Read the file you change and its neighbours. Match the existing structure.
- Never invent a dependency or a package name. Confirm it exists in this day's Arch core+extra before using it (see `pkgbuild-style` for the exact resolution method): merged/renamed/split traps (`atk`, `at-spi2-atk`; `cups` vs `libcups`, `pipewire` vs `libpipewire`; `gcc-libs` vs `libgcc`/`libstdc++`) are the known history.
- Never guess a `sha256sum`. Hash the actual distfile.

## The change

- Smallest diff that fixes the root cause. One concern per commit.
- No feature nobody asked for. No wrapper with one caller. No dead code. No TODO.
- Names say what the code does. That is the documentation.
- Comments: short `#topic` labels only - one line naming a constraint the code cannot show. Evidence notes in the `packages/rootapp-bin` PKGBUILD header form (what was verified, how, which date) are the model. No narratives, dated logs, banners, restated code or commented-out code.
- Sorted, deduplicated `depends=()` array, one package per line.

## Self-review before commit

1. `git diff` and read it as a stranger. Cut everything that is not needed.
2. `bash -n <changed .sh>` and `bash -n PKGBUILD` for every shell file you touched.
3. Does the change do exactly what the commit message says, nothing more?
4. Did I leave a debug line, commented-out code or unused variable? Remove it.
5. Is a secret, token or private path in the diff? Remove it.

## Commit

`type(scope): what and why`, imperative, under 72 characters. Body only for non-trivial changes: one `source:` URL.
