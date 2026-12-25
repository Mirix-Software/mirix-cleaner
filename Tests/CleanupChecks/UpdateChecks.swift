import Foundation

/// Checks for Homebrew cask update parsing/error classification and atomic self-update app swaps.
enum UpdateChecks {
    static func run() {
        homebrewOutdatedParsing()
        homebrewMetadataParsing()
        homebrewUpgradeClassification()
        askpassHelperUnderStrippedEnv()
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

    private static func homebrewMetadataParsing() {
        let payload = """
        Warning: Calling string comparison format for `depends_on macos:` is deprecated!
        {
          "formulae": [],
          "casks": [
            {
              "token": "kiri",
              "full_token": "libracoder/kiri/kiri",
              "name": ["Kiri"],
              "artifacts": [{"app": ["Kiri.app"]}]
            },
            {
              "token": "unused-app",
              "full_token": "unused-app",
              "name": ["Unused"],
              "artifacts": [{"app": ["Unused.app"]}]
            }
          ]
        }
        """
        let parsed = AppsService.parseCaskMetadataJSON(
            payload,
            wantedTokens: ["kiri"],
            pathExists: { $0 == "/Applications/Kiri.app" }
        )
        check("updates: metadata parser filters to wanted installed casks and keeps full tap token",
              parsed["kiri"]?.displayName == "Kiri"
              && parsed["kiri"]?.fullToken == "libracoder/kiri/kiri"
              && parsed["kiri"]?.appPath == "/Applications/Kiri.app"
              && parsed["unused-app"] == nil,
              "\(parsed)")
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
        check("updates: ShellRunner timeout maps to 5-minute message",
              AppsService.classifyCaskUpgradeOutcome(exitCode: -1, stdout: "", stderr: "Timed out", cancelled: false)
              == .failed("Update timed out after 5 minutes."))
        check("updates: curl connection timeout keeps real download error",
              AppsService.classifyCaskUpgradeOutcome(
                  exitCode: 1,
                  stdout: "",
                  stderr: "Error: Download failed on Cask 'kiri': curl: (28) Connection timed out after 10002 milliseconds",
                  cancelled: false
              ) == .failed("Download failed on Cask 'kiri': curl: (28) Connection timed out after 10002 milliseconds"))
    }

    private static func askpassHelperUnderStrippedEnv() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mirix-askpass-check-\(UUID().uuidString)", isDirectory: true)
        try! fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func runStripped(_ scriptURL: URL) -> (exitCode: Int32, stdout: String, stderr: String) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["-i", scriptURL.path]
            let outPipe = Pipe()
            let errPipe = Pipe()
            p.standardOutput = outPipe
            p.standardError = errPipe
            try! p.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (
                p.terminationStatus,
                String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? ""
            )
        }

        // 1. Success path under completely empty env (simulates brew env -i stripping custom vars).
        let okDir = root.appendingPathComponent("ok", isDirectory: true)
        try! fm.createDirectory(at: okDir, withIntermediateDirectories: true)
        let capturedLabelURL = okDir.appendingPathComponent("captured.txt")
        let fakeOK = okDir.appendingPathComponent("fake-osascript")
        try! """
        #!/bin/sh
        last=""
        for a in "$@"; do last="$a"; done
        printf '%s' "$last" > '\(capturedLabelURL.path)'
        printf '%s\\n' 's3cr3t-pw'
        """.write(to: fakeOK, atomically: true, encoding: .utf8)
        try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeOK.path)
        let okHelper = try! AppsService.writeAskpassHelper(in: okDir, appLabel: "Kiri's \"Beta\" App", osascriptPath: fakeOK.path)
        let okRes = runStripped(okHelper.askpassURL)
        let capturedLabel = (try? String(contentsOf: capturedLabelURL, encoding: .utf8)) ?? ""
        check("updates: askpass reads app label from tempDir under stripped env",
              okRes.exitCode == 0
              && okRes.stdout == "s3cr3t-pw\n"
              && capturedLabel == "Kiri's \"Beta\" App"
              && !fm.fileExists(atPath: okHelper.cancelFlagURL.path),
              "rc=\(okRes.exitCode) out=\(okRes.stdout.debugDescription) label=\(capturedLabel.debugDescription)")

        // 2. User cancel (-128) creates cancelled flag under stripped env.
        let cancelDir = root.appendingPathComponent("cancel", isDirectory: true)
        try! fm.createDirectory(at: cancelDir, withIntermediateDirectories: true)
        let fakeCancel = cancelDir.appendingPathComponent("fake-osascript")
        try! """
        #!/bin/sh
        printf '%s\\n' 'execution error: User canceled. (-128)' >&2
        exit 1
        """.write(to: fakeCancel, atomically: true, encoding: .utf8)
        try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCancel.path)
        let cancelHelper = try! AppsService.writeAskpassHelper(in: cancelDir, appLabel: "Bitwarden", osascriptPath: fakeCancel.path)
        let cancelRes = runStripped(cancelHelper.askpassURL)
        check("updates: askpass marks cancelled on -128 under stripped env",
              cancelRes.exitCode == 1 && fm.fileExists(atPath: cancelHelper.cancelFlagURL.path),
              "rc=\(cancelRes.exitCode) flag=\(fm.fileExists(atPath: cancelHelper.cancelFlagURL.path))")

        // 3. Non-cancel osascript failure (-1713) does NOT mark cancelled and forwards stderr.
        let failDir = root.appendingPathComponent("fail", isDirectory: true)
        try! fm.createDirectory(at: failDir, withIntermediateDirectories: true)
        let fakeFail = failDir.appendingPathComponent("fake-osascript")
        try! """
        #!/bin/sh
        printf '%s\\n' 'execution error: No user interaction allowed. (-1713)' >&2
        exit 1
        """.write(to: fakeFail, atomically: true, encoding: .utf8)
        try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeFail.path)
        let failHelper = try! AppsService.writeAskpassHelper(in: failDir, appLabel: "Bitwarden", osascriptPath: fakeFail.path)
        let failRes = runStripped(failHelper.askpassURL)
        check("updates: askpass does not misclassify non-cancel osascript error as cancel",
              failRes.exitCode == 1
              && !fm.fileExists(atPath: failHelper.cancelFlagURL.path)
              && failRes.stderr.contains("-1713"),
              "rc=\(failRes.exitCode) flag=\(fm.fileExists(atPath: failHelper.cancelFlagURL.path)) err=\(failRes.stderr)")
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
