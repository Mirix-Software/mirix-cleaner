# REVIEW.md

Code review policy, checklist, and GitHub PR review format for **Mirix Cleaner**.

## In-House Review Policy (No External SaaS Bots)

Mirix Cleaner does **not** use external SaaS review bots (such as CodeRabbit, Greptile, or third-party cloud review apps). All pull request reviews are performed directly by the maintainer's review workflow following this guide and published onto the GitHub PR under the maintainer's GitHub account via `gh`:

1. A structured top-level **Code Review Summary** comment on the PR.
2. Line-anchored **inline review comments** on specific diff lines whenever actionable findings exist.

Keep all PR descriptions, review summaries, and inline comments clean - no external SaaS banners, no marketing footers, and no AI co-author trailers.

## Review Process

1. Inspect the full PR diff against `main`, reading surrounding context in every modified file rather than isolated hunks.
2. Verify PR structure and evidence against `.github/PULL_REQUEST_TEMPLATE.md`:
   - `Problem` states concrete symptoms, root cause, or baseline cost.
   - `Change` explains exact per-file/per-module changes and preserved invariants.
   - Bug fixes and regressions answer the **Three bug questions** (why it happened, why tests/checks/review missed it, where else it occurs) and document **Prevention** when applicable.
   - `Verification` includes real proof (build + strict codesign, measured before/after numbers, screenshots/video for UI changes) - never bare "Tests pass".
3. Audit every technical category in Sections 1-5 below against the source code and build/test output.
4. Classify each finding by severity:
   - **Blocker** - Crash, data loss, security flaw, broken build/codesign, race condition, or regression of a core invariant. Must be fixed before merge.
   - **Major** - Significant behavioral bug, UI overlap/clipping, noticeable performance/CPU regression, or broken edge case. Should be fixed before merge.
   - **Minor** - Small edge case, maintainability issue, or suboptimal error handling.
   - **Nit** - Pure style/naming suggestion (non-blocking).
5. Post inline comments on exact diff lines (`POST /repos/Mirix-Software/mirix-cleaner/pulls/<N>/reviews` with `event: "COMMENT"`) and a single structured top-level summary comment (`gh pr comment <N>`).
6. **Resolution loop:** Every `Blocker` and `Major` finding must be fixed (or explicitly answered with rationale on its GitHub thread). After new commits are pushed, re-review the updated HEAD commit and post a follow-up verification comment confirming each prior finding is `CLOSED` with `0` unresolved blockers/majors before merge.

## GitHub PR Review Comment Format

### 1. Top-Level Summary Comment Template

```markdown
## Code Review Summary

**Verdict:** `APPROVED` | `CHANGES REQUESTED` · **Merge Risk:** `Low` | `Medium` | `High` · **Reviewed Commit:** `<sha7>` · **Unresolved Findings:** `<N>`

| Review Check | Status | Commit | Notes |
| :--- | :--- | :--- | :--- |
| Code & Correctness Review | Passed / Findings | `<sha7>` | ... |
| Security & Safety Review | Passed / Findings | `<sha7>` | ... |
| Architecture & Performance Review | Passed / Findings | `<sha7>` | ... |
| PR Format, Scope & Verification | Passed / Warnings | `<sha7>` | ... |

<details>
<summary><strong>Walkthrough</strong></summary>

| Layer / File(s) | Summary |
| :--- | :--- |
| `path/to/File.swift` | Concise summary of behavioral change. |

</details>

<details>
<summary><strong>Pre-merge Checks</strong></summary>

| Check | Status | Explanation |
| :--- | :--- | :--- |
| Title & Branch Conventions | Passed / Failed | Matches Conventional Commits v1.0.0 and summarizes primary change. |
| Description & Verification | Passed / Warning | Has Problem, Change, concrete Verification evidence (and Three bug questions for bug fixes). |
| Out-of-Scope Changes | Passed / Warning | Diff is scoped strictly to the PR goal with zero binaries, secrets, or stray edits. |
| Build & Signature | Passed / Failed | `./Scripts/build_app.sh` (0 warnings) and `codesign --verify --deep --strict`. |

</details>

<details>
<summary><strong>Security & Architecture Risk</strong></summary>

- **Blast Radius:** ...
- **Trust Boundaries & Controls:** ...
- **Concurrency & Memory Safety:** ...
- **Rollout & Rollback:** ...

</details>

### Findings

- None (or list grouped by `Blocker` / `Major` / `Minor` / `Nit` with `file:line`, failure scenario, and minimal fix).
```

### 2. Inline Diff Comment Template

Post inline findings via GitHub Pull Request Review API (`event: "COMMENT"`, `side: "RIGHT"`) using this concise structure:

```markdown
**[Major] Concurrency & Lifecycle - <short title>**

<Concrete failure scenario referencing exact symbols/lines.>

**Fix:** <Minimal concrete change, or a GitHub `suggestion` block when exact.>
```

## 1. Concurrency, Lifecycle & Thread Safety

- **Strict `@MainActor` isolation:** UI state (`AppState`), `NSWindow`/`NSPanel`, `NSStatusItem`, `NSWorkspace`, and `NSCursor` mutations run exclusively on `@MainActor`.
- **Render-thread & callback locks:** Any state shared between SceneKit's `SCNSceneRendererDelegate` (`PlanetMotionController`), `Pipe.readabilityHandler`, `URLSession` delegates, or background `DispatchQueue` closures is protected by `NSLock` without holding locks across blocking I/O or re-entrant callbacks.
- **Pipe deadlocks:** Subprocesses reading both stdout and stderr drain pipes concurrently or combine streams safely so large outputs cannot deadlock `waitUntilExit()`.
- **Cancellation & races:** Async tasks (`appUpdateTask`, `analyzeTask`, streaming watchers) check `Task.isCancelled` and generation tokens so stale completions never overwrite newer state.
- **Resource cleanup:** Observers (`NotificationCenter`, `NSEvent` monitors), timers, `SCNView.delegate`/`scene`, and `Process` handles are torn down cleanly in `dismantleNSView`, `teardown()`, `deinit`, or `shutdown()`.

## 2. Security & Destructive Action Safety

- **Self-updater (`AppUpdateService.swift`):**
  - Enforce `https://` and GitHub host validation (`github.com`, `*.github.com`, `*.githubusercontent.com`); when editing download code, ensure HTTP redirects are also validated against the host allowlist.
  - Verify extracted `.app` bundles are non-symlinks, match the expected `CFBundleIdentifier` (`Bundle.main.bundleIdentifier` / `"com.mirix.cleaner"`), and pass `codesign --verify --deep --strict`; when changing extraction logic, guard against zip-slip and symlink entries inside archives.
  - Keep atomic swap + rollback intact; never leave `/Applications/Mirix Cleaner.app` missing on failed swap, and clean up temporary staging directories on every error/cancel path.
- **File deletion & shell execution:**
  - Respect `moveCachesToTrash` and use `FileManager.trashItem` for app/leftover removal unless explicitly configured otherwise.
  - Never interpolate untrusted file paths, process names, or URLs into shell or AppleScript strings without safe argument arrays or strict escaping.
  - Keep cleaning, optimization, analysis, and telemetry native (zero external cleaner CLI dependencies).
  - Never print, log, or commit secrets, tokens, `.env`, or user-private data.

## 3. macOS Process, Memory & Telemetry Correctness

- **Zero subprocesses in the fast telemetry loop:** `AppState.sampleFastHardwareTelemetry()` (`1.0s` focused / `2.5s` unfocused, paused when telemetry UI is inactive) must run off `@MainActor` and stay strictly in-process (`NativeSMCReader`, `IOAccelerator`, `host_statistics64`, `getifaddrs`, `IOPSCopyPowerSourcesByType`).
- **Memory & byte units:** Decimal (1000-base `ByteFormatter.format` / `formatShort`) for disk, clean categories, and app sizes; binary (1024-base `ByteFormatter.formatMemory` / `formatMemoryShort`) for RAM and process `phys_footprint`.
- **Process grouping (`StatusService.swift`):**
  - Cycle-safe `responsiblePID` and `ppid` walks with bounded hop counts.
  - Never collapse `.regular` foreground GUI apps into another app; fold XPC services (`Virtualization`, `WebKit`, `AutoFill`, `Open/Save panels`), `.app` helpers, and child CLIs into their owning app with the host app's localized name and native icon.
  - Dynamic private-symbol lookups (`dlsym`) fail gracefully if a symbol is absent on future macOS versions.
- **Native API memory safety:** CoreFoundation/IOKit objects honor Create/Copy vs Get ownership rules (`takeRetainedValue` vs `takeUnretainedValue`, `IOObjectRelease`, `freeifaddrs`, CoreGraphics-owned buffers).

## 4. SceneKit, GPU & UI/UX Fidelity

- **Planet rendering (`PlanetSceneView.swift`):**
  - Driven via `SCNSceneRendererDelegate` with `ImageIO`-downsampled textures (`1024px` hero / `512px` compact) and ProMotion-aware refresh scaling (`60...120` FPS active, `24...30` FPS calm focused, `8` FPS visible unfocused, paused on occlusion/hidden).
  - Never attach SwiftUI `.shadow()` or `.clipShape()` directly to a live Metal `SCNView` (causes per-frame offscreen CoreAnimation passes).
- **Menu Bar popover (`MenuBarPanelController.swift`, `MenuBarPopoverView.swift`):**
  - Panel centers beneath the clicked status icon, anchors strictly below the macOS menu bar (`visibleFrame.maxY - 6`), never pulls the main window forward, and keeps open while interacting with child `.popover(arrowEdge: .bottom)` cards.
  - Compact badges and `Auto / Cool / Max` controls never truncate or wrap unexpectedly.
- **Window & cursor polish:**
  - All interactive elements in the titlebar, nav bar, cards, and popovers apply `.handCursor()`.
  - Screens fit cleanly at default (`1101x864`) and minimum (`920x610`) sizes.

## 5. Build, Verification & Repository Hygiene

- `./Scripts/build_app.sh` compiles with **0 Swift warnings and 0 errors**; any new Apple framework import is declared in both `Scripts/build_app.sh` and `Package.swift`.
- `codesign --verify --deep --strict "dist/Mirix Cleaner.app"` passes.
- Diff is scoped strictly to the task with no committed binaries (`dist/`, `.build/`), `.DS_Store`, or temporary `/tmp` test files.
- Branch name (`<type>/<short-kebab-description>`), commit messages, and PR title satisfy Conventional Commits v1.0.0 (`Scripts/check-git-conventions.sh`) with zero AI co-author trailers.
