# Contributing to Mirix Cleaner

Thank you for contributing to **Mirix Cleaner**! To keep history, changelogs, PRs, and CI high-signal, this repository enforces **Conventional Commits**, **structured branch names**, **evidence-based PR descriptions**, and **in-house code reviews** (both locally via `.githooks` and in GitHub Actions).

## Local Setup

Enable the repository Git hooks once after cloning:

```sh
git config core.hooksPath .githooks
```

This activates:
- `commit-msg` - validates commit headers against Conventional Commits.
- `pre-push` - validates branch names before pushing.

## Branch Naming

All work branches must use lowercase `<type>/<short-kebab-description>`:

```text
<type>/<short-kebab-description>
```

Allowed prefixes: `feat/`, `fix/`, `docs/`, `style/`, `refactor/`, `perf/`, `test/`, `build/`, `ci/`, `chore/`, `revert/`, `hotfix/`, `release/`.

Examples:
- `feat/menubar-bottom-popovers`
- `fix/updater-atomic-swap`
- `refactor/status-metric-rows`
- `docs/contributing-guide`
- `release/v1.1.0`

## Commit Messages (Conventional Commits)

Every commit message and Pull Request title must follow [Conventional Commits v1.0.0](https://www.conventionalcommits.org/):

```text
<type>(<optional-scope>): <imperative lowercase description>
<type>!: <breaking change description>
```

Allowed types:
- `feat` - new feature
- `fix` - bug fix
- `docs` - documentation only
- `style` - formatting / whitespace (no code behavior change)
- `refactor` - code restructuring without feature or bug fix
- `perf` - performance improvement
- `test` - adding or updating tests
- `build` - build system, packaging, or dependency updates
- `ci` - GitHub Actions workflows and repository automation
- `chore` - routine maintenance
- `revert` - reverting a previous commit

Suggested scopes: `menubar`, `status`, `clean`, `apps`, `optimize`, `analyze`, `updater`, `smc`, `theme`, `scripts`, `ci`, `docs`.

Examples:
- `feat(menubar): center floating panel beneath status bar icon`
- `fix(updater): validate downloaded archive symlinks before swap`
- `ci: enforce Conventional Commits and branch naming`
- `docs: add security policy and contributing guide`

## Pull Request Standard

Keep PRs focused on one problem and follow `.github/PULL_REQUEST_TEMPLATE.md`:

- **Problem:** Describe exact symptoms, root cause, or baseline numbers.
- **Change:** Summarize per-file/per-module changes and preserved invariants.
- **Three bug questions (for bug fixes and regressions):**
  1. Why it happened.
  2. Why tests, checks, and review missed it.
  3. Where else it occurs.
- **Prevention (when applicable):** Explain the guard, check, or regression test that stops this bug class from returning (and confirm it fails on revert).
- **Verification:** Provide concrete proof - before/after measurements, build & signature verification, and screenshots or videos for UI changes. "Tests pass" alone is not evidence. Use neutral mock data in screenshots; never expose personal host data.

## In-House Code Review (No External SaaS Bots)

We do **not** run third-party SaaS review bots (such as CodeRabbit, Greptile, or cloud bot connectors) on this repository. Every pull request is reviewed directly by maintainers against [REVIEW.md](./REVIEW.md):

- A structured **Code Review Summary** comment (Verdict, Merge Risk, review checks table, collapsible Walkthrough, Pre-merge Checks, Security & Architecture Risk, and Findings) is posted directly on the PR.
- Actionable findings are posted as line-anchored inline review comments on the PR diff.
- Every `Blocker` and `Major` finding must be fixed or answered and re-verified on the latest commit before merge.

## Before Opening a Pull Request

Build and verify the macOS app bundle locally:

```sh
./Scripts/build_app.sh
codesign --verify --deep --strict "dist/Mirix Cleaner.app"
./Scripts/run_checks.sh
```
