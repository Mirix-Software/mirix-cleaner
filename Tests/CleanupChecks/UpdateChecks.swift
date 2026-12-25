import Foundation

/// Checks for Homebrew cask update parsing/error classification and atomic self-update app swaps.
enum UpdateChecks {
    static func run() {
        homebrewOutdatedParsing()
        homebrewUpgradeClassification()
        selfUpdaterSwapAndRollback()
    }

    private static func homebrewOutdatedParsing() {
        let noisy = """
        Warning: Calling string comparison format for `depends_on macos:` is deprecated!
        {
          "formulae": [],
          "casks": [
            {"name": "bitwarden", "installed_versions": ["2025.3.1"], "current_version": "2026.11.2"},
            {"name": "kiri", "installed_versions": ["0.3.2"], "current_version": "0.3.4"}
          ]
        }
        """
        let parsed = AppsService.parseHomebrewOutdatedJSON(noisy)
        check("updates: parses outdated JSON with leading warnings",
              parsed.count == 2
              && parsed[0].token == "bitwarden" && parsed[0].currentVersion == "2025.3.1" && parsed[0].latestVersion == "2026.11.2"
              && parsed[1].token == "kiri" && parsed[1].latestVersion == "0.3.4",
              "\(parsed)")
        check("updates: invalid JSON returns empty list", AppsService.parseHomebrewOutdatedJSON("Warning only").isEmpty)
    }

    private static func homebrewUpgradeClassification() {
        check("updates: exit 0 means updated",
              AppsService.classifyCaskUpgradeOutcome(exitCode: 0, stdout: "==> Upgrading bitwarden", stderr: "", cancelled: false) == .updated)
        check("updates: already installed warning maps to alreadyUpToDate",
              AppsService.classifyCaskUpgradeOutcome(exitCode: 0, stdout: "", stderr: "Warning: Not upgrading bitwarden, the latest version is already installed", cancelled: false) == .alreadyUpToDate)
        check("updates: pinned not-upgrading warning fails cleanly",
              AppsService.classifyCaskUpgradeOutcome(exitCode: 0, stdout: "", stderr: "Warning: Not upgrading bitwarden, it is pinned", cancelled: false) == .failed("Not upgrading bitwarden, it is pinned"))
        check("updates: cancelled askpass maps to cancelled",
              AppsService.classifyCaskUpgradeOutcome(exitCode: 1, stdout: "", stderr: "sudo: no password was provided", cancelled: true) == .cancelled)
        check("updates: missing tty sudo error is explained",
              AppsService.classifyCaskUpgradeOutcome(exitCode: 1, stdout: "", stderr: "sudo: a terminal is required to read the password", cancelled: false) == .failed("Administrator password prompt was unavailable."))
        check("updates: existing app conflict is explained",
              AppsService.classifyCaskUpgradeOutcome(exitCode: 1, stdout: "", stderr: "Error: It seems there is already an App at '/Applications/Bitwarden.app'.", cancelled: false)
              == .failed("An existing copy of the app is already in /Applications. Reinstall or update it from the app itself."))
        check("updates: extracts Error line past tap warnings",
              AppsService.classifyCaskUpgradeOutcome(
                  exitCode: 1,
                  stdout: "",
                  stderr: "Warning: deprecated tap\nError: Cask 'kiri' failed to download.",
                  cancelled: false
              ) == .failed("Cask 'kiri' failed to download."))
    }

    private static func selfUpdaterSwapAndRollback() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mirix-swap-check-\(UUID().uuidString)", isDirectory: true)
        try! fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let service = AppUpdateService()

        // 1. Successful atomic swap removes staging and backup, leaving new version in place.
        let targetApp = root.appendingPathComponent("Mirix Cleaner.app", isDirectory: true)
        let staging = root.appendingPathComponent("staging-ok", isDirectory: true)
        let newApp = staging.appendingPathComponent("Mirix Cleaner.app", isDirectory: true)
        try! fm.createDirectory(at: targetApp, withIntermediateDirectories: true)
        try! "1.3.4".write(to: targetApp.appendingPathComponent("version.txt"), atomically: true, encoding: .utf8)
        try! fm.createDirectory(at: newApp, withIntermediateDirectories: true)
        try! "1.3.5".write(to: newApp.appendingPathComponent("version.txt"), atomically: true, encoding: .utf8)

        try! service.launchSwapScriptAndRelaunch(
            newAppURL: newApp,
            stagingDir: staging,
            targetAppURL: targetApp,
            waitForPID: 0,
            relaunch: false
        )
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let ver = try? String(contentsOf: targetApp.appendingPathComponent("version.txt"), encoding: .utf8)
            if ver == "1.3.5" && !fm.fileExists(atPath: staging.path) { break }
            usleep(50_000)
        }
        let installedVer = (try? String(contentsOf: targetApp.appendingPathComponent("version.txt"), encoding: .utf8)) ?? ""
        check("updates: detached swapper replaces app and cleans staging",
              installedVer == "1.3.5" && !fm.fileExists(atPath: staging.path),
              "version=\(installedVer) stagingExists=\(fm.fileExists(atPath: staging.path))")

        // 2. Failed move of missing newApp rolls back the previous app bundle intact.
        let stagingFail = root.appendingPathComponent("staging-fail", isDirectory: true)
        try! fm.createDirectory(at: stagingFail, withIntermediateDirectories: true)
        let missingNew = stagingFail.appendingPathComponent("Missing.app", isDirectory: true)
        try! service.launchSwapScriptAndRelaunch(
            newAppURL: missingNew,
            stagingDir: stagingFail,
            targetAppURL: targetApp,
            waitForPID: 0,
            relaunch: false
        )
        let deadline2 = Date().addingTimeInterval(5)
        while Date() < deadline2 && fm.fileExists(atPath: stagingFail.path) {
            usleep(50_000)
        }
        let rolledBackVer = (try? String(contentsOf: targetApp.appendingPathComponent("version.txt"), encoding: .utf8)) ?? ""
        check("updates: failed swap rolls back previous app bundle",
              rolledBackVer == "1.3.5" && !fm.fileExists(atPath: stagingFail.path),
              "version=\(rolledBackVer) stagingExists=\(fm.fileExists(atPath: stagingFail.path))")
    }
}
