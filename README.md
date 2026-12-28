<p align="center">
  <img src="Sources/MirixCleaner/Resources/AppIcon.png" width="84" height="84" alt="Mirix Cleaner" />
</p>

<h1 align="center">Mirix Cleaner</h1>

<p align="center">
  A native macOS cleaner, uninstaller, disk analyzer, and live system monitor.
</p>

<p align="center">
  <a href="https://github.com/Mirix-Software/mirix-cleaner/releases/latest"><strong>Releases</strong></a> ·
  <a href="https://mirix.tv/en/cleaner/">Website</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#features">Features</a> ·
  <a href="#install">Install</a> ·
  <a href="#questions">Questions</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="LICENSE">GPL-3.0</a> ·
  <a href="README.ru.md">Русский</a>
</p>

Mirix Cleaner is a free, open-source macOS app built in SwiftUI and native Apple frameworks. It scans caches, removes apps with their leftovers, maps disk usage, and monitors hardware telemetry without bundling any external CLI tools.

Requires macOS 14.0 or newer on Apple Silicon.

## Screenshots

### Status
![Status](docs/screenshots/status.png)

### Menu Bar
<p align="center">
  <img src="docs/screenshots/menubar.png" alt="Menu Bar Popover" width="380" />
</p>

### Clean
![Clean](docs/screenshots/clean.png)

### Clean, from December 15 to January 14
![Clean with snow, ornaments and a tree of stars](docs/screenshots/new-year.png)

### Apps
![Apps](docs/screenshots/apps.png)

### Analyze
![Analyze](docs/screenshots/analyze.png)

## Features

- **Clean** finds system and browser caches, app logs, developer artifacts, and installers, along with data that apps left behind and builds of your projects, all of them or only those you have not touched for a while. Review categories before deleting, and choose between Trash and direct removal. An open browser is quit only after a question and opened again. Includes a separate AI Tool Cleanup view for caches of Claude, Codex, Cursor, Antigravity, Gemini CLI, and Ollama, and for old sessions of 13 agents listed by their names.
- **Apps** uninstalls macOS apps along with their leftover support files, shows bundle and data sizes, tracks Homebrew Cask updates, and toggles login items and background services.
- **Optimize** runs safe macOS maintenance tasks including DNS cache flush, QuickLook and icon cache reset, corrupted preference repair, SQLite database vacuuming, and Spotlight checks.
- **Analyze** scans the whole disk or any folder into an interactive treemap with breadcrumb navigation, a Largest Files view, multi-select, Reveal in Finder, and Move to Trash.
- **Status** monitors CPU, GPU, memory, disk space, network throughput, Wi-Fi details, fan speeds, battery wattage, and connected Bluetooth accessory levels in real time. Includes a grouped process table, a process inspector modal, and native fan presets.
- **Menu Bar and Quick Tools** adds an animated menu bar status icon with a live hardware popover, Keep Screen On, Clean Screen blackout mode, Hide Desktop, and a floating Network and Speed Test panel.

## What it finds

| Where | What you can remove |
| --- | --- |
| **Browsers** | Caches of pages and code. Cookies, history and sign-ins stay |
| **Apps** | Caches, logs, crash reports and data of apps that are no longer on the Mac |
| **Development** | Caches of Xcode, Homebrew, npm, pnpm, pip, Go and Rust. Builds of projects, such as `node_modules`, `.next`, `target`, `DerivedData`, `Pods` and `.venv` |
| **AI agents** | Caches and old sessions of Claude Code, Codex, Cursor, Gemini CLI, GitHub Copilot CLI, Qwen Code, Kimi Code, Factory Droid, Pi, Continue, Cline, Roo Code and Kilo Code |
| **Installers** | Disk images, `.pkg` and `.iso` files, firmware for iPhone and iPad |
| **Trash** | What is already inside |

You see the list first and choose what to remove. Nothing is deleted until you press the button.

## Install

Download `Mirix-Cleaner-<version>-arm64.dmg` or `.zip` from [Releases](https://github.com/Mirix-Software/mirix-cleaner/releases/latest) and drag **Mirix Cleaner.app** into `/Applications`.

Grant **Full Disk Access** in System Settings so Clean and Analyze can scan all system caches and folders. Updates keep it.

<details>
<summary>macOS says "Mirix Cleaner" cannot be opened</summary>

Releases are signed with the project's own certificate instead of a paid Apple Developer one, so macOS Gatekeeper quarantines downloads from a browser. Clear the quarantine flag once:

```bash
xattr -cr "/Applications/Mirix Cleaner.app"
```

</details>

## Questions

### How do I delete old Claude Code, Codex and Cursor sessions on a Mac?

Open Clean and click the moon. It lists sessions older than 7, 14, 30, 60 or 90 days by their names and sizes. Check the ones you do not need and remove them.

### Can I delete `node_modules` and `DerivedData`?

Yes. `npm install` and the next build in Xcode bring them back. Mirix Cleaner lists such a folder only when it can tell that the project rebuilds it, and skips the ones committed to git.

### Can it delete something important?

It deletes only what you have checked. Caches can go to the Trash instead of being erased, there is a switch in Settings. An open browser is quit only after a question.

### Is it a free alternative to CleanMyMac?

It clears caches, removes apps with their leftovers, maps the disk and watches the Mac. There is no paid version and no subscription, and all of the code is here. It does not look for malware.

### Does it work on Intel Macs?

No. It needs Apple Silicon, that is M1 or newer, and macOS 14 or newer.

### Does it send data about me?

No. It goes online for updates on GitHub, for your public IP address on the Status screen, and for the speed test when you start it.

## Build from source

Requires Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/Mirix-Software/mirix-cleaner.git
cd mirix-cleaner
./Scripts/build_app.sh
open "dist/Mirix Cleaner.app"
```

To package `.dmg`, `.zip`, and `SHA256SUMS.txt` into `dist/`:

```bash
APP_VERSION=1.1.0 ./Scripts/package_release.sh
```

<details>
<summary>How it works under the hood</summary>

- **Disk scanning:** Parallel Darwin `getattrlistbulk` APFS traversal with hardlink deduplication and iCloud dataless-file protection.
- **Hardware telemetry:** In-process IOKit, Mach, CoreWLAN, and BSD APIs with adaptive background polling and zero subprocesses in the live loop.
- **Fan control:** Small native C helper (`mirix-smc`) for admin-authorized SMC fan preset writes.

</details>

## License

GPL-3.0-or-later. See [LICENSE](./LICENSE).
