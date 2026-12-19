# Mirix Cleaner - Antigravity Project Rules

Follow `AGENTS.md` at the repository root as the single source of truth for architecture, module map, runtime flows, build scripts, and invariants.

- Build and verify exclusively via `./Scripts/build_app.sh` and `codesign --verify --deep --strict "dist/Mirix Cleaner.app"`.
- Never modify files under `/Library/Developer/CommandLineTools`; `Scripts/build_app.sh` handles VFS overlays automatically.
- Keep zero subprocesses inside the adaptive background telemetry loop (`sampleFastHardwareTelemetry`) and zero external Mole CLI dependencies.
- Use offscreen SwiftUI `ImageRenderer` snapshot testing for UI checks; never steal the user's cursor, keyboard, or active window focus.
- Follow Conventional Commits (`<type>(<optional-scope>): <description>`) and `<type>/<short-kebab-description>` branch names (enforced by `.githooks/` and `.github/workflows/conventions.yml`).
- Format every PR per `.github/PULL_REQUEST_TEMPLATE.md` (`Problem`, `Change`, `Three bug questions` + `Prevention` for bug fixes, concrete `Verification`) and publish in-house Neon reviews directly to the GitHub PR per `REVIEW.md` instead of external bots like CodeRabbit.
