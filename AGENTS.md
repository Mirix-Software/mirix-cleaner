# AGENTS.md

Repository guide for AI coding agents working on **Mirix Cleaner**.

## Overview

Mirix Cleaner is a native macOS 14+ (Apple Silicon) SwiftUI desktop GUI built on top of the open-source [Mole CLI](https://github.com/tw93/Mole) (`mo`), bundled inside `Mirix Cleaner.app/Contents/Resources/mole`, paired with direct macOS native APIs (SceneKit, IOKit AppleSMC, `IOPSCopyPowerSourcesByType`, `IOAccelerator`, `host_statistics64`, `proc_pid_rusage`, `CoreWLAN`, `CoreAudio`, `ServiceManagement`).

## Project Structure

- `Sources/MirixCleaner/App/` - App entry (`MirixCleanerApp.swift`), central observable state (`AppState.swift`), root window + Quick Tools emblem menu (`MainWindowView.swift`).
- `Sources/MirixCleaner/Models/` - Codable/Sendable models for navigation tabs, clean categories, apps/leftovers, optimize tasks, disk analyze treemap, and status telemetry.
- `Sources/MirixCleaner/Services/`
  - `ShellRunner.swift` - Process runner preferring bundled `Contents/Resources/mole/mole` before Homebrew `mo`.
  - `NativeSMCReader.swift` - In-process IOKit `AppleSMC` reader (`<0.15ms`, zero subprocesses) for `PSTR` system watts, CPU/GPU/Storage/Airflow/Wi-Fi temperatures, and fan RPMs.
  - `StatusService.swift` - Streams `mo status --watch`, reads Mach memory breakdown, `getifaddrs` network counters + VPN detection, `CoreWLAN`, `IOPSCopyPowerSourcesByType(4)` accessory rings, grouped `phys_footprint` processes, `ProcessDetailSnapshot` inspector, `nettop`, and `networkQuality`.
  - `CleanService.swift`, `AppsService.swift`, `OptimizeService.swift`, `AnalyzeService.swift` - Module engines wrapping `mo` subcommands and native filesystem probes.
- `Sources/MirixCleaner/Views/` - SwiftUI screens grouped by feature (`Clean/`, `Apps/`, `Optimize/`, `Analyze/`, `Status/`, `MenuBar/`, `Modals/`).
- `Sources/MirixCleaner/Components/` - 3D SceneKit rotating planets (`PlanetSceneView.swift`), animated monochrome menu bar icon frames (`MenuBarIconAnimator.swift`), fullscreen wipe overlay (`CleanScreenOverlay.swift`).
- `Sources/MirixCleaner/Theme/` - Planetary palettes, `ByteFormatter` (decimal for disk/files vs binary 1024-base `formatMemory` for RAM/processes), reusable cards, badges, popovers, sparklines, and `handCursor()`.
- `Sources/SMCHelper/mirix-smc.c` - Native C helper compiled into `Contents/MacOS/mirix-smc` for admin-authorized SMC fan preset writes (`Auto`, `Cool`, `Max`).
- `Scripts/` - `fetch_mole.sh` (stages `Vendor/mole`), `build_app.sh` (compiles Swift + `mirix-smc` + bundles `Vendor/mole` + builds `.app`), `package_release.sh` (builds `.dmg`, `.zip`, and `SHA256SUMS.txt`).

## Building & Packaging

Always build through the shell scripts rather than raw `swift build`:

```bash
# Stage bundled Mole CLI (automatic during build_app.sh if missing)
./Scripts/fetch_mole.sh

# Compile and package dist/Mirix Cleaner.app
./Scripts/build_app.sh

# Build full release artifacts (.dmg, .zip, SHA256SUMS.txt)
APP_VERSION=1.0.0 ./Scripts/package_release.sh
```

Notes for agents:
- `Scripts/build_app.sh` invokes `swiftc` directly and automatically applies a VFS overlay when macOS Command Line Tools contain duplicate `module.modulemap` and `bridging.modulemap` files (`redefinition of module 'SwiftBridging'`). Never modify files under `/Library/Developer/CommandLineTools`.
- `Vendor/mole/` is gitignored and staged dynamically from Homebrew `mole`. Do not commit compiled binaries into `Vendor/mole/` or `dist/`.
- Remember to add any newly imported system framework to `SWIFTC_FLAGS` in `Scripts/build_app.sh` and `Package.swift`.

## Architecture & Performance Rules

- **Zero subprocesses in fast loops.** The 0.5-second telemetry loop in `AppState.sampleFastHardwareTelemetry()` must only call fast in-process C/IOKit/Mach/BSD APIs (`NativeSMCReader`, `IOAccelerator`, `host_statistics64`, `getifaddrs`, `IOPSCopyPowerSourcesByType`). Never spawn shell commands inside the 0.5s timer.
- **Non-interactive `mo` commands only.** Never invoke `mo purge` non-interactively (it starts a TUI expecting stdin). Safe non-interactive commands: `mo clean --dry-run`, `mo optimize --dry-run`, `mo optimize`, `mo analyze --json <path>`, `mo status --watch`, `mo status --json`, `mo history --json`.
- **Byte formatting.** Use `ByteFormatter.format` / `formatShort` (decimal 1000-base) for disk space, clean sizes, and app bundles. Use `ByteFormatter.formatMemory` / `formatMemoryShort` (binary 1024-base) for RAM and process memory so `36 GB` matches macOS Activity Monitor.
- **SceneKit efficiency.** Keep `PlanetSceneView` at `.multisampling2X` driven by `SCNSceneRendererDelegate` (`60...120` FPS ProMotion during active scan/drag/inertia, `60` FPS calm visible, paused on window occlusion) and keep live `SCNView` free of SwiftUI `.shadow()`/`.clipShape()` offscreen compositing passes.
- **Cursor & hit testing.** Interactive controls inside the transparent titlebar/nav bar must apply `.handCursor()` (which overrides `mouseDownCanMoveWindow` so window dragging does not steal cursor rects).
- **Safe destructive operations.** Respect `moveCachesToTrash` for cache cleanup and always move uninstalled apps/leftovers to Trash (`FileManager.trashItem`) unless explicitly requested otherwise.

## Testing & Verification

- After UI edits, rebuild `./Scripts/build_app.sh`, launch `dist/Mirix Cleaner.app`, and verify:
  - Zero Swift compiler warnings or errors.
  - Bundled `dist/Mirix Cleaner.app/Contents/Resources/mole/mole --version` runs standalone.
  - Layout fits cleanly at both default (`1101x864`) and minimum (`920x610`) window sizes.
  - Menu bar icon animates smoothly and popover renders without clipping.
  - Settled idle CPU stays low.
- For automated screen navigation during verification, the app listens for `DistributedNotificationCenter` notification `com.mirix.cleaner.navigate` with payloads such as `clean`, `apps`, `apps_updates`, `apps_startup`, `optimize`, `analyze`, `analyze_select`, `status`, `process_inspector`, `network_panel`, `logo_menu`, `about`, `settings`, `resize_min`, `resize_mole`.

## Releases & Git Conventions

- Tagging `vX.Y.Z` triggers `.github/workflows/release.yml`, which builds `Mirix Cleaner.app` on Apple Silicon (`macos-latest`), bundles the latest Homebrew `mole` CLI, packages `.dmg` + `.zip` + `SHA256SUMS.txt`, and publishes a GitHub Release automatically.
- Follow **Conventional Commits** (`<type>(<optional-scope>): <description>`, e.g. `feat(menubar): ...`, `fix(updater): ...`, `ci: ...`) for all commit messages and PR titles, and use `<type>/<short-kebab-description>` for branch names (e.g. `feat/menubar-bottom-popovers`, `fix/updater-atomic-swap`). Enable local hooks once with `git config core.hooksPath .githooks`; CI enforces both rules via `.github/workflows/conventions.yml` and `Scripts/check-git-conventions.sh`.
- Keep commit messages clean without AI co-author trailers.
- Never commit secrets, personal `.env` files, or `.DS_Store`.
