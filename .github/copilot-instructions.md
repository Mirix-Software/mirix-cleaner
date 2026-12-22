# Mirix Cleaner - Copilot Instructions

Follow `AGENTS.md` at the repository root as the authoritative project guide, module map, and architecture reference.

## Repository Map
- `Sources/MirixCleaner/App/` - App entry (`MirixCleanerApp.swift`), central observable state (`AppState.swift`), root window + Quick Tools emblem menu (`MainWindowView.swift`).
- `Sources/MirixCleaner/Models/` - Codable/Sendable models and shared `StatusMetricRows.swift` popover row builders.
- `Sources/MirixCleaner/Services/` - `FastDiskScanner.swift`, `ShellRunner.swift`, `NativeSMCReader.swift`, `StatusService.swift`, `CleanService.swift`, `InstalledSoftwareIndex.swift`, `LeftoverScanner.swift`, `StaleProjectScanner.swift`, `AppsService.swift`, `OptimizeService.swift`, `AnalyzeService.swift`, `AppUpdateService.swift`.
- `Sources/MirixCleaner/Views/` - SwiftUI screens (`Clean/`, `Apps/`, `Optimize/`, `Analyze/`, `Status/`, `MenuBar/`, `Modals/`).
- `Sources/MirixCleaner/Components/` & `Theme/` - 3D SceneKit planets, animated monochrome menu bar icon frames, reusable cards, popovers, sparklines, and `handCursor()`.
- `Sources/SMCHelper/mirix-smc.c` - Native C helper compiled into `Contents/MacOS/mirix-smc` for SMC fan preset writes.
- `Tests/CleanupChecks/` - cleanup rules checked on made-up Macs.
- `Scripts/` - `build_app.sh`, `run_checks.sh`, `compile_swift.sh`, `package_release.sh`, `check-git-conventions.sh`.

## Non-Negotiable Rules
- Always build through `./Scripts/build_app.sh` (never modify files under `/Library/Developer/CommandLineTools`).
- Zero subprocesses inside the adaptive background telemetry loop (`AppState.dispatchFastTelemetrySample()`) and zero external Mole CLI dependencies.
- Keep `ByteFormatter.format`/`formatShort` (decimal) for disk/files and `formatMemory` (binary 1024-base) for RAM/processes.
- Preserve HTTPS + GitHub domain allowlist, symlink rejection, bundle ID check, and atomic rollback in `AppUpdateService.swift`.
- Follow Conventional Commits (`<type>(<scope>): <description>`) and `<type>/<short-kebab-description>` branch naming (enforced by `.githooks/` and `.github/workflows/conventions.yml`).
- Format PR descriptions per `.github/PULL_REQUEST_TEMPLATE.md` (`Problem`, `Change`, `Three bug questions` + `Prevention` for bug fixes, concrete `Verification`) and publish in-house reviews directly to GitHub PRs per `REVIEW.md` (no external SaaS review bots like CodeRabbit).
- Verify edits with `./Scripts/build_app.sh`, `codesign --verify --deep --strict "dist/Mirix Cleaner.app"`, and `./Scripts/run_checks.sh` after changes in cleaning.
