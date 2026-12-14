# Contributing to Mirix Cleaner

Thank you for contributing to **Mirix Cleaner**! To keep history, changelogs, and CI clean, this repository enforces **Conventional Commits** and **structured branch names** both locally (via `.githooks`) and in GitHub Actions.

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
- `release/v1.0.2`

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

## Before Opening a Pull Request

Build and verify the macOS app bundle locally:

```sh
./Scripts/build_app.sh
codesign --verify --deep --strict "dist/Mirix Cleaner.app"
"dist/Mirix Cleaner.app/Contents/Resources/mole/mole" --version
```
