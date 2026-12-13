# Mirix Cleaner

[![CI](https://github.com/aerosstube/mirix-cleaner/actions/workflows/ci.yml/badge.svg)](https://github.com/aerosstube/mirix-cleaner/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/aerosstube/mirix-cleaner?color=55D497)](https://github.com/aerosstube/mirix-cleaner/releases/latest)
[![Platform](https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-222738?logo=apple)](https://github.com/aerosstube/mirix-cleaner/releases)
[![Powered by Mole](https://img.shields.io/badge/Powered%20by-Mole%20CLI-E6B84C)](https://github.com/tw93/Mole)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](./LICENSE)

**Mirix Cleaner** is a free, open-source, native macOS SwiftUI **GUI for [Mole](https://github.com/tw93/Mole)** (`mo`), the fast open-source macOS cleaner, optimizer, disk analyzer, and live system monitor.

Mirix Cleaner wraps the open-source **[Mole CLI](https://github.com/tw93/Mole)** directly inside the `.app` bundle (`Contents/Resources/mole`) so it works out of the box with zero extra setup, and pairs it with native macOS APIs (SceneKit 3D planets, in-process AppleSMC IOKit telemetry, `IOPSCopyPowerSourcesByType` accessory battery rings, `IOAccelerator` GPU utilization, Mach `host_statistics64`, `proc_pid_rusage`, `CoreWLAN`, `nettop`, and `networkQuality`).

---

## Screenshots

### Status - Live 0.5s Hardware Telemetry & Process Inspector
![Status](docs/screenshots/status.png)

### Menu Bar Popover & Animated Icon
<p align="center">
  <img src="docs/screenshots/menubar.png" alt="Menu Bar Popover" width="380" />
</p>

### Clean (Earth) & AI Tool Cleanup & Care (Moon)
![Clean](docs/screenshots/clean.png)

### Apps (Mars) - Deep Uninstaller, Homebrew Updates & Startup
![Apps](docs/screenshots/apps.png)

### Analyze (Jupiter) - Interactive Squarified Treemap
![Analyze](docs/screenshots/analyze.png)

---

## Features

- **Clean (Earth)** - Scans caches, logs, developer artifacts, installers, and orphaned leftovers via bundled `mo clean --dry-run`, with category-by-category review and safe Move-to-Trash cleanup. Includes the **AI Tool Cleanup & Care (Moon)** screen for Claude, Codex, Cursor, Antigravity, Gemini CLI, and Ollama caches and old worktrees.
- **Apps (Mars)** - Full app uninstaller (`Uninstall`) showing real app bundle sizes, deep data sizes, `App Store` / `Homebrew` badges, live running state, and expandable leftovers (`Ready to remove` and `More to review`). Also includes **Homebrew Cask Updates** (`Updates`) and **Login items / Background services** toggles (`Startup`).
- **Optimize (Mercury)** - Safe macOS maintenance routines powered by `mo optimize` (DNS cache, QuickLook, LaunchServices, saved states, font caches, Spotlight/system checks).
- **Analyze (Jupiter)** - Fast whole-disk and per-folder **Squarified Treemap** powered by `mo analyze --json`, with breadcrumb navigation, `This Folder` / `Largest Files` switcher, multi-select `Select` mode, Reveal in Finder, and Move to Trash.
- **Status (Sun)** - Real-time 0.5-second hardware dashboard:
  - **Health** score with system metadata popover (`Chip`, `CPU/GPU Cores`, `Memory`, `macOS` build, `Model Identifier`, `Uptime`).
  - **CPU / GPU / Memory** live per-core E+P bars, `IOAccelerator` GPU sparkline, Mach memory breakdown (`App / Wired / Compressed`), and session peak temperatures (`Max`).
  - **Battery** 0.5s real-time `AppleSMC PSTR` wattage sparkline, adapter telemetry popover, and live circular rings for MacBook + connected Bluetooth accessories (AirPods, charging cases, peripherals via `IOPSCopyPowerSourcesByType`).
  - **Free Space / Network / Fan** disk I/O speeds, dual-line Download + Upload curves, `CoreWLAN` Wi-Fi signal/PHY/band + copyable IPv4 & Public IP, and real `AppleSMC` fan control (`Auto`, `Cool`, `Max`).
  - **Process Table & Inspector** grouped by application using real `phys_footprint`, sortable columns, inline search, pinned rows, 7-action menu, and a full **Process Detail Inspector** modal (parent process tree, threads, open files, disk I/O, executable, command, working directory, child processes).
- **Quick Tools & Menu Bar** - Animated monochrome menu bar comet-star icon (accelerates with CPU load, pause/flip in Settings), full live Menu Bar popover with toggleable `Memory / % CPU` process sort, **Keep Screen On** (`caffeinate`), **Clean Screen** blackout overlay, **Hide Desktop**, and floating **Network & Speed Test** panel (`nettop` + Apple `networkQuality`).

---

## Installation

### Download a Prebuilt Release (Recommended)

1. Go to the [Releases](https://github.com/aerosstube/mirix-cleaner/releases/latest) page and download `Mirix-Cleaner-<version>-arm64.dmg` (or `.zip`).
2. Open the `.dmg` and drag **Mirix Cleaner.app** into `/Applications`.
3. Because releases are ad-hoc signed (without paid Apple Developer notarization), clear the quarantine attribute once if macOS shows a security warning on first launch:

```bash
xattr -cr "/Applications/Mirix Cleaner.app"
```

> **Requirements:** macOS 14.0 (Sonoma) or newer on Apple Silicon (`arm64`). Grant **Full Disk Access** in System Settings for complete cache and disk scans.

### Build from Source

Requires Xcode Command Line Tools (`xcode-select --install`) and [Homebrew](https://brew.sh) (used to stage the open-source `mole` CLI inside the bundle):

```bash
git clone https://github.com/aerosstube/mirix-cleaner.git
cd mirix-cleaner
./Scripts/build_app.sh
open "dist/Mirix Cleaner.app"
```

To build full release artifacts (`.dmg`, `.zip`, and `SHA256SUMS.txt`):

```bash
APP_VERSION=1.0.0 ./Scripts/package_release.sh
```

---

## Automated Releases

GitHub Actions handles CI and Releases automatically:

- **CI (`.github/workflows/ci.yml`)** runs on every push to `main` and pull request on `macos-15`, staging `mole`, compiling Swift + `mirix-smc`, and verifying bundle integrity and codesigning.
- **Release (`.github/workflows/release.yml`)** runs automatically when pushing a version tag:

```bash
git tag v1.0.0
git push origin v1.0.0
```

This builds `Mirix Cleaner.app` with the latest open-source `mole` CLI bundled inside, creates `Mirix-Cleaner-1.0.0-arm64.dmg`, `Mirix-Cleaner-1.0.0-arm64.zip`, and `SHA256SUMS.txt`, and publishes a GitHub Release with generated release notes.

---

## Powered by Mole

Mirix Cleaner is a native macOS GUI built on top of the open-source **[Mole](https://github.com/tw93/Mole)** CLI project created by [tw93](https://github.com/tw93):

- Upstream Mole CLI repository: **https://github.com/tw93/Mole**
- Mole project website: **https://mole.fit**

All core cleaning catalogs, system optimization routines, disk analyzer (`analyze-go`), and status telemetry streams are powered by `mo` (bundled verbatim inside `Mirix Cleaner.app/Contents/Resources/mole` under `GPL-3.0-or-later`).

## License

Released under the **GNU General Public License v3.0 (GPL-3.0-or-later)** — see [LICENSE](./LICENSE).
