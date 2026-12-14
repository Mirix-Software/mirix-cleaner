# Mirix Cleaner - Copilot Instructions

Follow `AGENTS.md` at the repository root as the authoritative project guide, module map, and architecture reference.

## Repository Map
- `Sources/MirixCleaner/App/` - App entry (`MirixCleanerApp.swift`), central observable state (`AppState.swift`), root window + Quick Tools emblem menu (`MainWindowView.swift`).
- `Sources/MirixCleaner/Models/` - Codable/Sendable models and shared `StatusMetricRows.swift` popover row builders.
- `Sources/MirixCleaner/Services/` - `ShellRunner.swift`, `NativeSMCReader.swift`, `StatusService.swift`, `CleanService.swift`, `AppsService.swift`, `OptimizeService.swift`, `AnalyzeService.swift`, `AppUpdateService.swift`.
- `Sources/MirixCleaner/Views/` - SwiftUI screens (`Clean/`, `Apps/`, `Optimize/`, `Analyze/`, `Status/`, `MenuBar/`, `Modals/`).
- `Sources/MirixCleaner/Components/` & `Theme/` - 3D SceneKit planets, animated monochrome menu bar icon frames, reusable cards, popovers, sparklines, and `handCursor()`.
- `Sources/SMCHelper/mirix-smc.c` - Native C helper compiled into `Contents/MacOS/mirix-smc` for SMC fan preset writes.
- `Scripts/` - `fetch_mole.sh`, `build_app.sh`, `package_release.sh`, `check-git-conventions.sh`.

## Non-Negotiable Rules
- Always build through `./Scripts/build_app.sh` (never modify files under `/Library/Developer/CommandLineTools`).
- Zero subprocesses inside the 0.5s telemetry loop (`AppState.sampleFastHardwareTelemetry()`).
- Never invoke interactive `mo purge` non-interactively; only use safe non-interactive `mo` commands.
- Keep `ByteFormatter.format`/`formatShort` (decimal) for disk/files and `formatMemory` (binary 1024-base) for RAM/processes.
- Preserve HTTPS + GitHub domain allowlist, symlink rejection, bundle ID check, and atomic rollback in `AppUpdateService.swift`.
- Follow Conventional Commits (`<type>(<scope>): <description>`) and `<type>/<short-kebab-description>` branch naming (enforced by `.githooks/` and `.github/workflows/conventions.yml`).
- Verify edits with `./Scripts/build_app.sh` and `codesign --verify --deep --strict "dist/Mirix Cleaner.app"`.
