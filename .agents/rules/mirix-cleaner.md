# Mirix Cleaner - Antigravity Project Rules

Follow `AGENTS.md` at the repository root as the single source of truth for architecture, module map, runtime flows, build scripts, and invariants.

- Build and verify exclusively via `./Scripts/build_app.sh` and `codesign --verify --deep --strict "dist/Mirix Cleaner.app"`.
- Never modify files under `/Library/Developer/CommandLineTools`; `Scripts/build_app.sh` handles VFS overlays automatically.
- Keep zero subprocesses inside the 0.5-second telemetry loop (`sampleFastHardwareTelemetry`) and never run interactive `mo purge`.
- Use offscreen SwiftUI `ImageRenderer` snapshot testing for UI checks; never steal the user's cursor, keyboard, or active window focus.
- Follow Conventional Commits (`<type>(<optional-scope>): <description>`) and `<type>/<short-kebab-description>` branch names (enforced by `.githooks/` and `.github/workflows/conventions.yml`).
