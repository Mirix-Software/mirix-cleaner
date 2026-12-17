# AGENTS.md

Repository guide for AI coding agents working on **Mirix Cleaner**. For code-review criteria and severity rules, see [REVIEW.md](./REVIEW.md).

## Overview

Mirix Cleaner is a native macOS 14+ (Apple Silicon) SwiftUI desktop GUI built on top of the open-source [Mole CLI](https://github.com/tw93/Mole) (`mo`), bundled inside `Mirix Cleaner.app/Contents/Resources/mole`, paired with direct macOS native APIs (SceneKit, IOKit AppleSMC, `IOPSCopyPowerSourcesByType`, `IOAccelerator`, `host_statistics64`, `proc_pid_rusage`, `responsibility_get_pid_responsible_for_pid`, `CoreWLAN`, `CoreAudio`, `ServiceManagement`).

## Project Structure

- `Sources/MirixCleaner/App/` - App entry + `AppDelegate` (`MirixCleanerApp.swift`), central observable state (`AppState.swift`), root window + Quick Tools emblem menu (`MainWindowView.swift`).
- `Sources/MirixCleaner/Models/` - Codable/Sendable models for navigation tabs, clean categories, apps/leftovers, optimize tasks, disk analyze treemap, status telemetry, and shared popover row builders (`StatusMetricRows.swift`).
- `Sources/MirixCleaner/Services/`
  - `ShellRunner.swift` - Process runner preferring bundled `Contents/Resources/mole/mole` before Homebrew `mo`.
  - `NativeSMCReader.swift` - In-process IOKit `AppleSMC` reader (`<0.15ms`, zero subprocesses) for `PSTR` system watts, CPU/GPU/Storage/Airflow/Wi-Fi temperatures, and fan RPMs.
  - `StatusService.swift` - Streams `mo status --watch`, reads Mach memory breakdown, `getifaddrs` network counters + VPN detection, `CoreWLAN`, `IOPSCopyPowerSourcesByType(4)` accessory rings, grouped `phys_footprint` processes (with `responsibility_get_pid_responsible_for_pid` XPC/VM attribution and `.app` bundle resolution), `ProcessDetailSnapshot` inspector, `nettop`, and `networkQuality`.
  - `CleanService.swift`, `AppsService.swift`, `OptimizeService.swift`, `AnalyzeService.swift` - Module engines wrapping `mo` subcommands and native filesystem probes.
  - `AppUpdateService.swift` - GitHub Releases self-updater with HTTPS + GitHub host validation (`github.com`, `*.github.com`, `*.githubusercontent.com`), non-symlink `.app` check, `Bundle.main.bundleIdentifier` + codesign verification, and atomic rollback app swap.
- `Sources/MirixCleaner/Views/` - SwiftUI screens grouped by feature (`Clean/`, `Apps/`, `Optimize/`, `Analyze/`, `Status/`, `MenuBar/`, `Modals/`), including native `NSStatusItem` + borderless floating `MenuBarPanelController.swift` centered beneath the status icon and `UpdateModalView.swift`.
- `Sources/MirixCleaner/Components/` - 3D SceneKit rotating planets with ProMotion VSync `SCNSceneRendererDelegate` (`PlanetSceneView.swift`), animated monochrome menu bar icon frames (`MenuBarIconAnimator.swift`), fullscreen wipe overlay (`CleanScreenOverlay.swift`).
- `Sources/MirixCleaner/Theme/` - Planetary palettes, `ByteFormatter` (decimal for disk/files vs binary 1024-base `formatMemory` for RAM/processes), reusable cards, badges, bottom-anchored popovers (`ClickableBadgePill`), sparklines, `ScreenWiperIcon`, and `handCursor()`.
- `Sources/SMCHelper/mirix-smc.c` - Native C helper compiled into `Contents/MacOS/mirix-smc` for admin-authorized SMC fan preset writes (`Auto`, `Cool`, `Max`).
- `Scripts/` - `fetch_mole.sh` (stages `Vendor/mole`), `build_app.sh` (compiles Swift + `mirix-smc` + bundles `Vendor/mole` + builds `.app`), `package_release.sh` (builds `.dmg`, `.zip`, and `SHA256SUMS.txt`), `check-git-conventions.sh` (enforces Conventional Commits and branch naming locally via `.githooks/` and in CI).

## Building & Packaging

Always build through the shell scripts rather than raw `swift build`:

```bash
# Stage bundled Mole CLI (automatic during build_app.sh if missing)
./Scripts/fetch_mole.sh

# Compile and package dist/Mirix Cleaner.app
./Scripts/build_app.sh

# Verify bundle signature and bundled Mole CLI
codesign --verify --deep --strict "dist/Mirix Cleaner.app"
"dist/Mirix Cleaner.app/Contents/Resources/mole/mole" --version

# Build full release artifacts (.dmg, .zip, SHA256SUMS.txt)
APP_VERSION=1.0.4 ./Scripts/package_release.sh
```

Notes for agents:
- `Scripts/build_app.sh` invokes `swiftc` directly and automatically applies a VFS overlay when macOS Command Line Tools contain duplicate `module.modulemap` and `bridging.modulemap` files (`redefinition of module 'SwiftBridging'`). Never modify files under `/Library/Developer/CommandLineTools`.
- `Vendor/mole/` is gitignored and staged dynamically from Homebrew `mole`. Do not commit compiled binaries into `Vendor/mole/` or `dist/`.
- Remember to add any newly imported system framework to `SWIFTC_FLAGS` in `Scripts/build_app.sh` and `Package.swift`.

## Architecture & Performance Rules

- **Zero subprocesses in fast loops.** The 0.5-second telemetry loop in `AppState.sampleFastHardwareTelemetry()` must only call fast in-process C/IOKit/Mach/BSD APIs (`NativeSMCReader`, `IOAccelerator`, `host_statistics64`, `getifaddrs`, `IOPSCopyPowerSourcesByType`). Never spawn shell commands inside the 0.5s timer.
- **Non-interactive `mo` commands only.** Never invoke `mo purge` non-interactively (it starts a TUI expecting stdin). Safe read-only commands: `mo clean --dry-run`, `mo installer --dry-run --debug`, `mo optimize --dry-run`, `mo analyze --json [path]`, `mo status --watch`, `mo status --json`, `mo history --json`, `mo uninstall --list`, `mo uninstall --dry-run -- <name>`. Real `mo optimize` prompts via macOS GUI auth when sudo is required, and real `mo uninstall` / permanent `mo clean` run inside a controlled PTY (`/usr/bin/script -qF /dev/null`) only after explicit user action in the UI.
- **Process grouping.** Group helper subprocesses AND launchd-hosted macOS XPC services (`Virtualization.VirtualMachine`, WebKit, AutoFill, Open/Save panels) under their responsible host app via `responsibility_get_pid_responsible_for_pid` (never swallow `.regular` activation-policy foreground GUI apps into another app) and outer `.app` bundle path resolution.
- **Byte formatting.** Use `ByteFormatter.format` / `formatShort` (decimal 1000-base) for disk space, clean sizes, and app bundles. Use `ByteFormatter.formatMemory` / `formatMemoryShort` (binary 1024-base) for RAM and process memory so `36 GB` matches macOS Activity Monitor.
- **SceneKit efficiency.** Keep `PlanetSceneView` at `.multisampling2X` driven by `SCNSceneRendererDelegate` (`60...120` FPS ProMotion during active scan/drag/inertia, `60` FPS calm visible, paused on window occlusion) and keep live `SCNView` free of SwiftUI `.shadow()`/`.clipShape()` offscreen compositing passes.
- **Background disk scans.** Keep parallel recursive filesystem sizing (`AnalyzeService`, `CleanService`, `AppsService`) off `@MainActor` at `.utility` / `.userInitiated` priority so UI and Metal render loops stay stutter-free.
- **Cursor & hit testing.** Interactive controls inside the transparent titlebar/nav bar must apply `.handCursor()`, and `MenuBarPanelController` must keep the floating panel anchored below the macOS menu bar (`visibleFrame.maxY - 6`), centered under the status icon, with child `.popover(arrowEdge: .bottom)` panels staying open on click.
- **Safe destructive operations & updater hardening.** Respect `moveCachesToTrash` for cache cleanup, move uninstalled apps/leftovers to Trash (`FileManager.trashItem`), and preserve all security checks in `AppUpdateService.swift` (HTTPS + GitHub host check, non-symlink `.app` check, bundle identifier + codesign verification, atomic rollback).

## Testing & Verification

- Never touch the user's real cursor, keyboard, or active window focus for UI tests; use offscreen SwiftUI `ImageRenderer` snapshots or headless Swift harnesses instead, and verify runtime changes in a separate bundle copy (`dist/Mirix Cleaner.app`) before replacing `/Applications/Mirix Cleaner.app`.
- After code edits, rebuild `./Scripts/build_app.sh` and verify:
  - Zero Swift compiler warnings or errors.
  - `codesign --verify --deep --strict "dist/Mirix Cleaner.app"` passes.
  - Bundled `dist/Mirix Cleaner.app/Contents/Resources/mole/mole --version` runs standalone.
  - Layout fits cleanly at default (`1101x864`), minimum (`920x610`), and Menu Bar (`340x836`) sizes.
  - Menu bar icon animates smoothly, detail popovers open strictly below badges (`arrowEdge: .bottom`), and settled idle CPU stays low.
- Before opening or merging a PR, review changes against [REVIEW.md](./REVIEW.md).

## Releases & Git Conventions

- Tagging `vX.Y.Z` triggers `.github/workflows/release.yml`, which builds `Mirix Cleaner.app` on Apple Silicon (`macos-latest`), bundles the latest Homebrew `mole` CLI, packages `.dmg` + `.zip` + `SHA256SUMS.txt`, and publishes a GitHub Release automatically.
- Follow **Conventional Commits** (`<type>(<optional-scope>): <description>`, e.g. `feat(menubar): ...`, `fix(status): ...`, `ci: ...`) for all commit messages and PR titles, and use `<type>/<short-kebab-description>` for branch names (e.g. `feat/menubar-bottom-popovers`, `fix/xpc-process-grouping`). Enable local hooks once with `git config core.hooksPath .githooks`; CI enforces both rules via `.github/workflows/conventions.yml` and `Scripts/check-git-conventions.sh`.
- Protected branches (`Protect main`) and version tags (`Protect version tags` for `refs/tags/v*`) are enforced via GitHub Rulesets.
- Keep commit messages, PR descriptions, and release notes clean without AI co-author trailers.
- Never commit secrets, personal `.env` files, or `.DS_Store`.
