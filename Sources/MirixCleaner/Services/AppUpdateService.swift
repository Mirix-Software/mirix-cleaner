import Foundation
import AppKit
import CryptoKit

struct AppReleaseInfo: Sendable, Equatable {
    let version: String
    let tagName: String
    let title: String
    let notes: String
    let releaseURL: URL
    let zipAssetURL: URL?
    let zipAssetSize: Int64
    let dmgAssetURL: URL?
    let checksumsAssetURL: URL?
    let zipAssetName: String?

    init(
        version: String,
        tagName: String,
        title: String,
        notes: String,
        releaseURL: URL,
        zipAssetURL: URL?,
        zipAssetSize: Int64,
        dmgAssetURL: URL?,
        checksumsAssetURL: URL? = nil,
        zipAssetName: String? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.notes = notes
        self.releaseURL = releaseURL
        self.zipAssetURL = zipAssetURL
        self.zipAssetSize = zipAssetSize
        self.dmgAssetURL = dmgAssetURL
        self.checksumsAssetURL = checksumsAssetURL
        self.zipAssetName = zipAssetName
    }
}

enum AppUpdateState: Equatable {
    case idle
    case checking
    case upToDate(current: String, latest: String, releaseURL: URL)
    case available(AppReleaseInfo)
    case downloading(version: String, progress: Double, downloadedBytes: Int64, totalBytes: Int64)
    case installing(version: String)
    case failed(message: String, releasesURL: URL)

    /// The state without its payload, so download progress does not count as a phase change for animations.
    enum Stage: Hashable { case checking, upToDate, available, downloading, installing, failed }

    var stage: Stage {
        switch self {
        case .idle, .checking: return .checking
        case .upToDate: return .upToDate
        case .available: return .available
        case .downloading: return .downloading
        case .installing: return .installing
        case .failed: return .failed
        }
    }
}

enum AppUpdateError: LocalizedError {
    case invalidResponse
    case httpError(Int)
    case noDownloadAsset
    case extractionFailed(String)
    case invalidBundle(String)
    case nonWritableLocation(extractedAppURL: URL)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "GitHub returned an unexpected response."
        case .httpError(let code):
            return "GitHub Releases request failed (HTTP \(code))."
        case .noDownloadAsset:
            return "No macOS archive was attached to this release."
        case .extractionFailed(let detail):
            return "Failed to unpack update archive: \(detail)"
        case .invalidBundle(let detail):
            return "Downloaded update failed integrity verification: \(detail)"
        case .nonWritableLocation:
            return "Current app location is read-only. Move Mirix Cleaner.app into /Applications to install updates automatically."
        case .cancelled:
            return "Download cancelled."
        }
    }
}

/// Checks GitHub Releases for new Mirix Cleaner versions and performs verified in-place self-updates.
final class AppUpdateService: @unchecked Sendable {
    static let repoSlug = "Mirix-Software/mirix-cleaner"
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest")!
    static let releasesPageURL = URL(string: "https://github.com/\(repoSlug)/releases")!

    static var currentVersion: String {
        let raw = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
        return normalizeVersion(raw)
    }

    static func normalizeVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        let cNorm = normalizeVersion(candidate)
        let curNorm = normalizeVersion(current)
        let cParts = numericComponents(of: cNorm)
        let curParts = numericComponents(of: curNorm)
        let count = max(cParts.count, curParts.count)
        for i in 0..<count {
            let a = i < cParts.count ? cParts[i] : 0
            let b = i < curParts.count ? curParts[i] : 0
            if a != b { return a > b }
        }
        // Stable release (no prerelease tag) beats a prerelease of the same version (e.g. 1.1.0 > 1.1.0-beta.1)
        let cIsPre = cNorm.contains("-")
        let curIsPre = curNorm.contains("-")
        if cIsPre != curIsPre {
            return !cIsPre && curIsPre
        }
        return false
    }

    static func validatedGitHubURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return nil
        }
        if host == "github.com" || host.hasSuffix(".github.com") || host.hasSuffix(".githubusercontent.com") {
            return url
        }
        return nil
    }

    private static func numericComponents(of raw: String) -> [Int] {
        let cleaned = normalizeVersion(raw).split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        return cleaned.split(separator: ".").map { Int($0) ?? 0 }
    }

    private struct GitHubReleasePayload: Decodable {
        struct Asset: Decodable {
            let name: String
            let size: Int64
            let browser_download_url: String
        }
        let tag_name: String
        let name: String?
        let body: String?
        let html_url: String
        let assets: [Asset]
    }

    private let lock = NSLock()
    private var activeSession: URLSession?
    private var activeTask: URLSessionDownloadTask?
    private var releasesByZipURL: [URL: AppReleaseInfo] = [:]
    private var stagingToRelease: [URL: AppReleaseInfo] = [:]

    func fetchLatestRelease() async throws -> AppReleaseInfo {
        var req = URLRequest(url: Self.latestReleaseAPI)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 12
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Mirix-Cleaner/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        let delegate = GitHubRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw AppUpdateError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AppUpdateError.httpError(http.statusCode)
        }

        let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        let version = Self.normalizeVersion(payload.tag_name)
        let releaseURL = Self.validatedGitHubURL(payload.html_url) ?? Self.releasesPageURL

        let zipAsset = payload.assets.first(where: { $0.name.hasSuffix("-arm64.zip") })
            ?? payload.assets.first(where: { $0.name.hasSuffix(".zip") })
        let dmgAsset = payload.assets.first(where: { $0.name.hasSuffix("-arm64.dmg") })
            ?? payload.assets.first(where: { $0.name.hasSuffix(".dmg") })
        let checksumsAsset = payload.assets.first(where: { $0.name == "SHA256SUMS.txt" })

        let zipURL = Self.validatedGitHubURL(zipAsset?.browser_download_url)
        let info = AppReleaseInfo(
            version: version,
            tagName: payload.tag_name,
            title: (payload.name?.isEmpty == false ? payload.name! : "Mirix Cleaner \(payload.tag_name)"),
            notes: Self.cleanReleaseNotes(payload.body ?? ""),
            releaseURL: releaseURL,
            zipAssetURL: zipURL,
            zipAssetSize: zipAsset?.size ?? 0,
            dmgAssetURL: Self.validatedGitHubURL(dmgAsset?.browser_download_url),
            checksumsAssetURL: Self.validatedGitHubURL(checksumsAsset?.browser_download_url),
            zipAssetName: zipAsset?.name
        )

        if let zipURL {
            lock.withLock {
                releasesByZipURL[zipURL] = info
            }
        }
        return info
    }

    func cancelDownload() {
        lock.lock()
        let task = activeTask
        let session = activeSession
        activeTask = nil
        activeSession = nil
        lock.unlock()
        task?.cancel()
        session?.invalidateAndCancel()
    }

    func downloadArchive(
        from url: URL,
        expectedSize: Int64,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async throws -> (stagingDir: URL, zipURL: URL) {
        if Task.isCancelled {
            throw AppUpdateError.cancelled
        }

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirix-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let destZip = stagingDir.appendingPathComponent("Mirix-Cleaner-update.zip")

        lock.withLock {
            if let release = releasesByZipURL[url] {
                stagingToRelease[stagingDir] = release
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let resumeLock = NSLock()
                var didResume = false
                let finishContinuation: (Result<(stagingDir: URL, zipURL: URL), Error>) -> Void = { [weak self] result in
                    resumeLock.lock()
                    guard !didResume else {
                        resumeLock.unlock()
                        return
                    }
                    didResume = true
                    resumeLock.unlock()

                    switch result {
                    case .success(let value):
                        continuation.resume(returning: value)
                    case .failure(let err):
                        if let self {
                            self.lock.lock()
                            self.stagingToRelease.removeValue(forKey: stagingDir)
                            self.lock.unlock()
                        }
                        try? FileManager.default.removeItem(at: stagingDir)
                        continuation.resume(throwing: err)
                    }
                }

                var capturedSession: URLSession?
                let delegate = DownloadProgressDelegate(
                    destinationURL: destZip,
                    expectedSize: expectedSize,
                    onProgress: onProgress
                ) { [weak self] result in
                    let finishedSession = capturedSession
                    capturedSession = nil
                    if let self {
                        self.lock.lock()
                        if let finishedSession, self.activeSession === finishedSession {
                            self.activeTask = nil
                            self.activeSession = nil
                        }
                        self.lock.unlock()
                    }
                    finishedSession?.finishTasksAndInvalidate()

                    switch result {
                    case .success(let savedURL):
                        finishContinuation(.success((stagingDir, savedURL)))
                    case .failure(let err):
                        finishContinuation(.failure(err))
                    }
                }

                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 30
                config.timeoutIntervalForResource = 300
                let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                capturedSession = session

                var req = URLRequest(url: url)
                req.cachePolicy = .reloadIgnoringLocalCacheData
                req.setValue("Mirix-Cleaner/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")

                let task = session.downloadTask(with: req)
                let cancelledBeforeResume: Bool
                self.lock.lock()
                if Task.isCancelled {
                    cancelledBeforeResume = true
                } else {
                    self.activeSession = session
                    self.activeTask = task
                    cancelledBeforeResume = false
                }
                self.lock.unlock()

                if cancelledBeforeResume {
                    capturedSession = nil
                    task.cancel()
                    session.invalidateAndCancel()
                    finishContinuation(.failure(AppUpdateError.cancelled))
                    return
                }
                task.resume()
            }
        } onCancel: {
            self.cancelDownload()
        }
    }

    /// Verifies archive SHA-256, extracts, verifies codesign and version integrity, and stages install.
    func verifyAndStageInstall(
        stagingDir: URL,
        zipURL: URL,
        expectedRelease: AppReleaseInfo? = nil
    ) async throws -> URL {
        let release = expectedRelease ?? takePendingRelease(for: stagingDir)
        guard let release else {
            throw AppUpdateError.invalidBundle("Missing release metadata for SHA-256 verification.")
        }
        guard let checksumsURL = release.checksumsAssetURL,
              let zipAssetName = release.zipAssetName,
              !zipAssetName.isEmpty else {
            throw AppUpdateError.invalidBundle("Release is missing SHA256SUMS.txt checksum metadata.")
        }

        let checksumsText = try await fetchChecksumsText(from: checksumsURL)
        guard let expectedHash = Self.parseSHA256Sum(from: checksumsText, matchingFileName: zipAssetName) else {
            throw AppUpdateError.invalidBundle("SHA-256 checksum entry missing for \(zipAssetName).")
        }
        let actualHash = try Self.sha256Hex(of: zipURL)
        guard actualHash == expectedHash else {
            throw AppUpdateError.invalidBundle("SHA-256 checksum mismatch")
        }

        let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let unzip = try runTool("/usr/bin/ditto", args: ["-xk", zipURL.path, extractDir.path])
        guard unzip.exitCode == 0 else {
            throw AppUpdateError.extractionFailed(unzip.stderr.isEmpty ? "ditto exit \(unzip.exitCode)" : unzip.stderr)
        }

        let extractedApp = findAppBundle(in: extractDir)
        guard let appURL = extractedApp else {
            throw AppUpdateError.invalidBundle("Mirix Cleaner.app not found in archive.")
        }

        let mainBin = appURL.appendingPathComponent("Contents/MacOS/MirixCleaner")
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard FileManager.default.isExecutableFile(atPath: mainBin.path),
              let plist = NSDictionary(contentsOf: infoPlistURL) as? [String: Any] else {
            throw AppUpdateError.invalidBundle("Required binary or Info.plist missing inside app bundle.")
        }

        let expectedBundleID = Bundle.main.bundleIdentifier ?? "com.mirix.cleaner"
        guard let extractedBundleID = plist["CFBundleIdentifier"] as? String,
              extractedBundleID == expectedBundleID else {
            let actual = (plist["CFBundleIdentifier"] as? String) ?? "missing"
            throw AppUpdateError.invalidBundle("Bundle identifier mismatch (\(actual)).")
        }
        guard let extractedVer = plist["CFBundleShortVersionString"] as? String,
              !extractedVer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppUpdateError.invalidBundle("Missing CFBundleShortVersionString in Info.plist.")
        }
        guard Self.isNewerVersion(extractedVer, than: Self.currentVersion) else {
            throw AppUpdateError.invalidBundle("Update version \(extractedVer) is not newer than current version \(Self.currentVersion).")
        }
        guard Self.normalizeVersion(extractedVer) == Self.normalizeVersion(release.version) else {
            throw AppUpdateError.invalidBundle("Update version mismatch (expected \(release.version), found \(extractedVer)).")
        }

        _ = try? runTool("/usr/bin/xattr", args: ["-cr", appURL.path])

        let signCheck = try runTool("/usr/bin/codesign", args: ["--verify", "--deep", "--strict", appURL.path])
        guard signCheck.exitCode == 0 else {
            throw AppUpdateError.invalidBundle("Code signature verification failed.")
        }

        let targetApp = Bundle.main.bundleURL
        guard targetApp.pathExtension == "app" else {
            throw AppUpdateError.nonWritableLocation(extractedAppURL: appURL)
        }

        let parentDir = targetApp.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw AppUpdateError.nonWritableLocation(extractedAppURL: appURL)
        }

        return appURL
    }

    private func takePendingRelease(for stagingDir: URL) -> AppReleaseInfo? {
        lock.lock()
        defer { lock.unlock() }
        return stagingToRelease.removeValue(forKey: stagingDir)
    }

    private func fetchChecksumsText(from url: URL) async throws -> String {
        guard let validated = Self.validatedGitHubURL(url.absoluteString) else {
            throw AppUpdateError.invalidBundle("Invalid checksums URL.")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let delegate = GitHubRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: validated)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Mirix-Cleaner/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw AppUpdateError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AppUpdateError.httpError(http.statusCode)
        }
        guard data.count <= 64 * 1024, let text = String(data: data, encoding: .utf8) else {
            throw AppUpdateError.invalidBundle("Invalid SHA256SUMS.txt payload.")
        }
        return text
    }

    private static func parseSHA256Sum(from text: String, matchingFileName fileName: String) -> String? {
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2 else { continue }
            let hash = String(parts[0]).lowercased()
            guard hash.count == 64, hash.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { continue }
            var name = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") {
                name = String(name.dropFirst())
            }
            if name == fileName {
                return hash
            }
        }
        return nil
    }

    private static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        let chunkSize = 256 * 1024
        var keepReading = true
        while keepReading {
            try autoreleasepool {
                if let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
                    hasher.update(data: chunk)
                } else {
                    keepReading = false
                }
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func launchSwapScriptAndRelaunch(
        newAppURL: URL,
        stagingDir: URL,
        targetAppURL: URL? = nil,
        waitForPID: Int32? = nil,
        relaunch: Bool = true
    ) throws {
        let targetApp = targetAppURL ?? Bundle.main.bundleURL
        let pid = waitForPID ?? ProcessInfo.processInfo.processIdentifier
        let parentDir = targetApp.deletingLastPathComponent()
        let backupURL = parentDir.appendingPathComponent(".MirixCleaner.backup-\(pid)")
        let fallbackBackupURL = stagingDir.appendingPathComponent(".MirixCleaner.backup-\(pid)")

        // Detached shell swapper: waits for current PID exit, aborts if still alive,
        // keeps backup in target's parent directory for same-volume atomic APFS swap,
        // falls back to stagingDir only if needed, rolls back on failure, and cleans staging.
        let script = """
        trap '' HUP
        PID="$1"
        TARGET="$2"
        NEW_APP="$3"
        STAGING="$4"
        BACKUP="$5"
        FALLBACK_BACKUP="$6"
        SHOULD_RELAUNCH="$7"

        relaunch_if_needed() {
            if [ "$SHOULD_RELAUNCH" = "1" ]; then
                /usr/bin/open -n "$TARGET"
            fi
        }

        i=0
        while [ "$PID" -gt 0 ] && kill -0 "$PID" 2>/dev/null && [ $i -lt 100 ]; do
            sleep 0.2
            i=$((i + 1))
        done

        if [ "$PID" -gt 0 ] && kill -0 "$PID" 2>/dev/null; then
            rm -rf -- "$STAGING"
            exit 1
        fi

        rm -rf -- "$BACKUP" "$FALLBACK_BACKUP"
        ACTIVE_BACKUP="$BACKUP"
        if ! mv -- "$TARGET" "$BACKUP" 2>/dev/null; then
            ACTIVE_BACKUP="$FALLBACK_BACKUP"
            if ! mv -- "$TARGET" "$FALLBACK_BACKUP"; then
                relaunch_if_needed
                rm -rf -- "$STAGING"
                exit 1
            fi
        fi

        if mv -- "$NEW_APP" "$TARGET"; then
            rm -rf -- "$ACTIVE_BACKUP"
            /usr/bin/xattr -cr "$TARGET" 2>/dev/null || true
            relaunch_if_needed
            rm -rf -- "$STAGING"
        else
            if mv -- "$ACTIVE_BACKUP" "$TARGET" 2>/dev/null; then
                relaunch_if_needed
                rm -rf -- "$STAGING"
            fi
        fi
        """

        // Spawn via double-fork (`nohup ... &`) and reap the immediate launcher shell so the
        // swapper reparents to launchd and survives NSApp.terminate(nil) cleanly.
        let launcher = """
        /usr/bin/nohup /bin/sh -c "$1" mirix-updater "$2" "$3" "$4" "$5" "$6" "$7" "$8" </dev/null >/dev/null 2>&1 &
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            "-c", launcher, "mirix-updater-launcher",
            script, "\(pid)", targetApp.path, newAppURL.path, stagingDir.path,
            backupURL.path, fallbackBackupURL.path, relaunch ? "1" : "0"
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
    }

    private func isRealAppDirectory(_ url: URL) -> Bool {
        guard url.pathExtension == "app",
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true,
              values.isSymbolicLink != true else {
            return false
        }
        return true
    }

    private func findAppBundle(in root: URL) -> URL? {
        let direct = root.appendingPathComponent("Mirix Cleaner.app")
        if isRealAppDirectory(direct) {
            return direct
        }
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return items.first(where: { isRealAppDirectory($0) })
    }

    private func runTool(_ path: String, args: [String]) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()

        // Drain stdout and stderr concurrently before waitUntilExit to prevent 64 KB pipe deadlocks.
        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.wait()
        proc.waitUntilExit()

        let out = String(data: outData, encoding: .utf8) ?? ""
        let err = String(data: errData, encoding: .utf8) ?? ""
        return (proc.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines), err.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func cleanReleaseNotes(_ body: String) -> String {
        let cleaned = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Bug fixes and performance improvements." : cleaned
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let expectedSize: Int64
    private let onProgress: @Sendable (Double, Int64, Int64) -> Void
    private let completion: (Result<URL, Error>) -> Void
    private let lock = NSLock()
    private var completed = false
    private var lastProgressEmit: TimeInterval = 0
    private var maxBytesReported: Int64 = 0

    init(
        destinationURL: URL,
        expectedSize: Int64,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        self.destinationURL = destinationURL
        self.expectedSize = expectedSize
        self.onProgress = onProgress
        self.completion = completion
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        lock.unlock()
        completion(result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedSize
        let now = Date.timeIntervalSinceReferenceDate
        lock.lock()
        let isFinished = total > 0 && totalBytesWritten >= total
        guard totalBytesWritten >= maxBytesReported else {
            lock.unlock()
            return
        }
        guard isFinished || (now - lastProgressEmit) >= 0.05 else {
            lock.unlock()
            return
        }
        lastProgressEmit = now
        maxBytesReported = totalBytesWritten
        lock.unlock()

        let progress = total > 0 ? min(1.0, max(0.0, Double(totalBytesWritten) / Double(total))) : 0
        onProgress(progress, totalBytesWritten, total)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(AppUpdateError.httpError(http.statusCode)))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destinationURL)
            try FileManager.default.moveItem(at: location, to: destinationURL)
            finish(.success(destinationURL))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let validated = AppUpdateService.validatedGitHubURL(request.url?.absoluteString) else {
            completionHandler(nil)
            finish(.failure(AppUpdateError.invalidBundle("Blocked untrusted redirect.")))
            task.cancel()
            return
        }
        var nextRequest = request
        nextRequest.url = validated
        completionHandler(nextRequest)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if (error as NSError).code == NSURLErrorCancelled {
                finish(.failure(AppUpdateError.cancelled))
            } else {
                finish(.failure(error))
            }
        } else {
            // Safeguard: if session completed without error and without calling didFinishDownloadingTo, never hang continuation.
            finish(.failure(AppUpdateError.invalidResponse))
        }
    }
}

private final class GitHubRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let validated = AppUpdateService.validatedGitHubURL(request.url?.absoluteString) else {
            completionHandler(nil)
            task.cancel()
            return
        }
        var nextRequest = request
        nextRequest.url = validated
        completionHandler(nextRequest)
    }
}
