# AGENTS.md

Repository guide for AI coding agents working on **Mirix Cleaner**. For code-review criteria and severity rules, see [REVIEW.md](./REVIEW.md).

## Overview

Mirix Cleaner is a 100% pure native macOS 14+ (Apple Silicon) SwiftUI desktop application powered directly by Swift and macOS system APIs (Darwin `getattrlistbulk(2)`, SceneKit, IOKit `AppleSMC`, `IOPSCopyPowerSourcesByType`, `IOAccelerator`, `host_statistics64`, `proc_pid_rusage`, `responsibility_get_pid_responsible_for_pid`, `CoreWLAN`, `CoreAudio`, `CoreServices`, `ServiceManagement`) with zero external cleaner CLI dependencies.

## Project Structure

- `Sources/MirixCleaner/App/` - App entry + `AppDelegate` (`MirixCleanerApp.swift`), central observable state (`AppState.swift`), root window + Quick Tools emblem menu (`MainWindowView.swift`).
- `Sources/MirixCleaner/Models/` - Codable/Sendable models for navigation tabs, clean categories, apps/leftovers, optimize tasks, disk analyze treemap, status telemetry, release notes, and shared popover row builders (`StatusMetricRows.swift`).
- `Sources/MirixCleaner/Services/`
  - `ShellRunner.swift` - Subprocess runner for system utilities (`brew`, `launchctl`, `defaults`, `killall`), standardized UTF-8 environment builder, safe path removal/Trash helpers (`isSafeRemovalPath`, `removeItem`), and fast Darwin `getattrlistbulk(2)` sizing helpers (`itemSize`, `deepSize`).
  - `FastDiskScanner.swift` - Native Darwin `getattrlistbulk(2)` parallel APFS filesystem scanner with in-memory hierarchical `DiskTreeIndex`, hardlink deduplication, `SF_DATALESS` iCloud protection, same-volume guards, cooperative `DiskScanCancellation`, and 150 ms live progress streaming.
  - `NativeSMCReader.swift` - In-process IOKit `AppleSMC` reader (`<0.15ms`, zero subprocesses) for `PSTR` system watts, CPU/GPU/Storage/Airflow/Wi-Fi temperatures, and fan RPMs.
  - `StatusService.swift` - Native system telemetry service reading live `AppleSmartBattery` telemetry (`IsCharging`, `ExternalConnected`, `TimeRemaining`, `PowerTelemetryData`), Mach memory breakdown, `getifaddrs` network counters + VPN detection, `CoreWLAN`, `IOPSCopyPowerSourcesByType(4)` accessory rings (`airpodspro.chargingcase.wireless`, `airpodspro`, etc.), grouped `phys_footprint` processes (with `responsibility_get_pid_responsible_for_pid` XPC/VM attribution and `.app` bundle resolution), `ProcessDetailSnapshot` inspector, `nettop`, and `networkQuality`.
  - `CleanService.swift`, `OptimizeService.swift` - Pure native Swift/Darwin cleaning and macOS maintenance engines using direct filesystem probes, Trash/direct removal, and macOS system utilities.
  - `InstalledSoftwareIndex.swift`, `LeftoverScanner.swift`, `StaleProjectScanner.swift` - Search for data of removed apps and builds of projects. The index collects everything installed on the Mac (apps on any disk, plug-ins, package managers, command line tools, macOS components) with the data folder names that apps declare themselves.
  - `BrowserRestarter.swift` - Quits open browsers before `CleanService` removes their caches and opens them again. Which browsers are open is known from the locks of Chromium and Firefox, so browsers outside of the list work too.
  - `AISessions.swift` - Where AI agents keep their sessions and how they name them. A new agent is one more line in `AISessionStore.all`.
  - `AppsService.swift`, `AnalyzeService.swift` - High-speed pure native Swift/Darwin engines powered by `FastDiskScanner` (`getattrlistbulk(2)`), parallel Caskroom/leftover discovery, safe Trash + single-prompt admin elevation uninstall, and instant `<1 ms` in-memory folder navigation.
  - `AppUpdateService.swift` - GitHub Releases self-updater with HTTPS + GitHub host validation (`github.com`, `*.github.com`, `*.githubusercontent.com`), non-symlink `.app` check, `Bundle.main.bundleIdentifier` + codesign verification, and atomic rollback app swap.
- `Sources/MirixCleaner/Views/` - SwiftUI screens grouped by feature (`Clean/`, `Apps/`, `Optimize/`, `Analyze/`, `Status/`, `MenuBar/`, `Modals/`), including native `NSStatusItem` + borderless floating `MenuBarPanelController.swift` centered beneath the status icon and `UpdateModalView.swift`.
- `Sources/MirixCleaner/Components/` - 3D SceneKit rotating planets with ProMotion VSync `SCNSceneRendererDelegate` (`PlanetSceneView.swift`), animated monochrome menu bar icon frames (`MenuBarIconAnimator.swift`), fullscreen wipe overlay (`CleanScreenOverlay.swift`), window moving and title bar double click (`WindowFrame.swift`).
- `Sources/MirixCleaner/NewYear/` - The look of the main window from December 15 to January 14 (`NewYearSeason.swift`). It is turned off in Settings.
  - `SnowField.swift`, `SnowfallView.swift` - Falling snow, the same as in Phencord. The numbers say where every flake is, Core Animation moves the layers outside of the app, and a small mask melts them at texts and above lists. `SnowfallNSView` also has the clock of the look and listens to the mouse and to the moves of its window (`WindowWatch`).
  - `SnowPile.swift`, `SnowStages.swift`, `LyingSnow.swift`, `SnowCap.swift` - Snow on the navigation bar, on the main button and on the lower edge of a screen. The mouse sweeps it away in grains, and it grows back in 14 seconds: a thin layer, hills, then drips.
  - `Ornament.swift`, `Pendulum.swift` - Planets that hang and swing.
  - `StarTree.swift` - A tree of stars that lights up with a cleanup.
- `Sources/MirixCleaner/Theme/` - Planetary palettes, `ByteFormatter` (decimal for disk/files vs binary 1024-base `formatMemory` for RAM/processes), reusable cards, badges, bottom-anchored popovers (`ClickableBadgePill`), sparklines, `ScreenWiperIcon`, and `handCursor()`.
- `Sources/SMCHelper/mirix-smc.c` - Native C helper compiled into `Contents/MacOS/mirix-smc` for admin-authorized SMC fan preset writes (`Auto`, `Cool`, `Max`).
- `Tests/CleanupChecks/` - Cleanup rules checked on made-up Macs in temporary folders, the release notes of the update window, moving and zooming of a window outside of every screen, and the New Year look.
- `Scripts/` - `build_app.sh` (compiles Swift + `mirix-smc` + builds `.app`), `run_checks.sh` (runs `Tests/CleanupChecks`), `compile_swift.sh` (compiler flags and the parallel compile step shared by both), `package_release.sh` (builds `.dmg`, `.zip`, and `SHA256SUMS.txt`), `check-git-conventions.sh` (enforces Conventional Commits and branch naming locally via `.githooks/` and in CI).

## Building & Packaging

Always build through the shell scripts rather than raw `swift build`:

```bash
# Compile and package dist/Mirix Cleaner.app
./Scripts/build_app.sh

# Verify bundle signature
codesign --verify --deep --strict "dist/Mirix Cleaner.app"

# Check the cleanup rules on made-up Macs
./Scripts/run_checks.sh

# Build full release artifacts (.dmg, .zip, SHA256SUMS.txt)
APP_VERSION=1.1.0 ./Scripts/package_release.sh
```

Notes for agents:
- The scripts invoke `swiftc` directly and `Scripts/compile_swift.sh` automatically applies a VFS overlay when macOS Command Line Tools contain duplicate `module.modulemap` and `bridging.modulemap` files (`redefinition of module 'SwiftBridging'`). Never modify files under `/Library/Developer/CommandLineTools`.
- Do not commit compiled binaries into `dist/` or `.build/`.
- Remember to add any newly imported system framework to `Scripts/compile_swift.sh` and `Package.swift`.

## Architecture & Performance Rules

- **Zero subprocesses in fast loops.** The adaptive fast telemetry loop in `AppState.dispatchFastTelemetrySample()` (`1.0s` focused / `2.5s` unfocused, paused when telemetry views are hidden or on non-Status tabs) runs off `@MainActor` on a serial utility queue and must only call fast in-process C/IOKit/Mach/BSD APIs (`NativeSMCReader`, `IOAccelerator`, `host_statistics64`, `getifaddrs`, `IOPSCopyPowerSourcesByType`). Never spawn shell commands inside this loop.
- **Pure native Swift/Darwin engines.** All cleaning (`CleanService`), optimization (`OptimizeService`), app discovery/leftovers/uninstallation (`AppsService`), disk analysis (`AnalyzeService`), and telemetry (`StatusService`) run natively via Swift/Darwin/IOKit/Mach APIs (`FastDiskScanner` with `getattrlistbulk(2)`) with zero external cleaner CLI dependencies. Privileged maintenance or uninstall steps prompt via macOS GUI authorization only after explicit user action.
- **Process grouping.** Group helper subprocesses AND launchd-hosted macOS XPC services (`Virtualization.VirtualMachine`, WebKit, AutoFill, Open/Save panels) under their responsible host app via `responsibility_get_pid_responsible_for_pid` (never swallow `.regular` activation-policy foreground GUI apps into another app) and outer `.app` bundle path resolution.
- **Byte formatting.** Use `ByteFormatter.format` / `formatShort` (decimal 1000-base) for disk space, clean sizes, and app bundles. Use `ByteFormatter.formatMemory` / `formatMemoryShort` (binary 1024-base) for RAM and process memory so `36 GB` matches macOS Activity Monitor.
- **SceneKit efficiency.** Keep `PlanetSceneView` driven by `SCNSceneRendererDelegate` with `ImageIO`-downsampled textures (`1024px` hero / `512px` compact), `.multisampling2X` on hero planets and `.none` on compact planets, adaptive refresh (`60...120` FPS ProMotion during active scan/drag/inertia, `24...30` FPS calm focused, `8` FPS visible unfocused, paused when hidden or occluded), and keep live `SCNView` free of SwiftUI `.shadow()`/`.clipShape()` offscreen compositing passes.
- **Background disk scans.** Keep parallel recursive filesystem sizing (`AnalyzeService`, `CleanService`, `AppsService`) off `@MainActor` at `.utility` / `.userInitiated` priority so UI and Metal render loops stay stutter-free.
- **New Year look.** Falling snow costs the app nothing, so never move flakes from the code: change `SnowField` or the mask instead. Everything else moves by the one clock of `SnowfallNSView`, and it stands still (`rate` is `0`) unless an ornament swings, the window moves, grains fall (`60` FPS) or swept snow grows (`10...30` FPS). Snow stops behind another window. With Reduce Motion there are no flakes and the lying snow stays full. No snow gets under text: mark new texts of the planet screens with `.sheltersFromSnow()`. Lying snow never takes a press, it only watches the mouse. The numbers of flakes and piles are those of Phencord, and `NewYearChecks` holds them. Without the look every screen stays as it is.
- **Cursor & hit testing.** The main window moves by any place without an active element, so every active element must apply `.handCursor()`, which also keeps the window still, and a view that handles the mouse itself must apply `.keepsWindowStill()`. `MenuBarPanelController` must keep the floating panel anchored below the macOS menu bar (`visibleFrame.maxY - 6`), centered under the status icon, with child `.popover(arrowEdge: .bottom)` panels staying open on click. It closes when another app of the Dock comes to the front, not when Mirix Cleaner loses the focus, because questions of macOS take the focus too.
- **Leftovers on any Mac.** Never list apps, vendors or paths of a particular Mac: other Macs have other apps, languages, disks and package managers. Read names from the apps and from macOS itself, treat everything unclear as installed, keep such items unchecked, and add a made-up Mac to `Tests/CleanupChecks` for every new rule.
- **Nothing is skipped silently.** An item that cannot be cleaned now, like the cache of an open browser, stays in the list with the reason. A limit in a check must not hide large folders. An age hides things too, so builds are listed at any age until the person chooses another one, and a build in use is marked. Sessions, worktrees and data of apps cannot be made again, they keep their age limit. A folder called temporary may still hold data: `~/.gemini/tmp` has the chats and the memory of Gemini CLI.
- **Safe destructive operations & updater hardening.** Respect `moveCachesToTrash` for cache cleanup while the `Trash` row in Clean is unchecked (a checked row deletes items directly and empties the whole Trash last, except installers and app data that the run keeps there), ask before data of removed apps is deleted for good, offer nothing from Downloads except installers and unfinished downloads, ask before an archive that holds more than a program is checked, never touch the cache of an open browser without quitting it after a question, move uninstalled apps/leftovers to Trash (`FileManager.trashItem`), and preserve all security checks in `AppUpdateService.swift` (HTTPS + GitHub host check, non-symlink `.app` check, bundle identifier + codesign verification, atomic rollback).

## Testing & Verification

- Never touch the user's real cursor, keyboard, or active window focus for UI tests; use offscreen SwiftUI `ImageRenderer` snapshots or headless Swift harnesses instead, and verify runtime changes in a separate bundle copy (`dist/Mirix Cleaner.app`) before replacing `/Applications/Mirix Cleaner.app`.
- After code edits, rebuild `./Scripts/build_app.sh` and verify:
  - Zero Swift compiler warnings or errors.
  - `./Scripts/run_checks.sh` passes after changes in cleaning.
  - `codesign --verify --deep --strict "dist/Mirix Cleaner.app"` passes.
  - Layout fits cleanly at default (`1101x864`), minimum (`920x610`), and Menu Bar (`340x836`) sizes.
  - Menu bar icon animates smoothly, detail popovers open strictly below badges (`arrowEdge: .bottom`), and settled idle CPU stays low.
- Before opening or merging a PR, structure the PR body per `.github/PULL_REQUEST_TEMPLATE.md` (`Problem`, `Change`, `Three bug questions` + `Prevention` for bug fixes, and concrete `Verification` evidence - never bare "Tests pass") and run an in-house code review against [REVIEW.md](./REVIEW.md) (no CodeRabbit or external SaaS review bots), publishing the structured **Code Review Summary** comment and any line-anchored inline comments directly onto the GitHub PR via `gh`.

## Releases & Git Conventions

- Tagging `vX.Y.Z` triggers `.github/workflows/release.yml`, which builds `Mirix Cleaner.app` for Apple Silicon (on `macos-26-intel`), packages `.dmg` + `.zip` + `SHA256SUMS.txt`, and publishes a GitHub Release automatically.
- Releases are signed with the certificate from the `release` environment, always on a clean machine of GitHub. macOS gives Full Disk Access to this signature, so another certificate would take the permission away from everybody who updates. The workflow stops when the signature is not the expected one.
- Follow **Conventional Commits** (`<type>(<optional-scope>): <description>`, e.g. `feat(menubar): ...`, `fix(status): ...`, `ci: ...`) for all commit messages and PR titles, and use `<type>/<short-kebab-description>` for branch names (e.g. `feat/menubar-bottom-popovers`, `fix/xpc-process-grouping`). Enable local hooks once with `git config core.hooksPath .githooks`; CI enforces both rules via `.github/workflows/conventions.yml` and `Scripts/check-git-conventions.sh`.
- Protected branches (`Protect main`) and version tags (`Protect version tags` for `refs/tags/v*`) are enforced via GitHub Rulesets.
- Keep commit messages, PR descriptions, and release notes clean without AI co-author trailers.
- Never commit secrets, personal `.env` files, or `.DS_Store`.
