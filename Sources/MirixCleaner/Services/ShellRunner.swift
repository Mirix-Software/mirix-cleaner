import Foundation
import AppKit

struct ShellResult: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

enum ShellRunner {
    static let isUsingBundledMo: Bool = {
        if let resPath = Bundle.main.resourcePath {
            let bundled = "\(resPath)/mole/mole"
            return FileManager.default.isExecutableFile(atPath: bundled)
        }
        return false
    }()

    static let moPath: String? = {
        var candidates: [String] = []
        if let resPath = Bundle.main.resourcePath {
            candidates.append("\(resPath)/mole/mole")
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/mo",
            "/usr/local/bin/mo"
        ])
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }()

    static let brewPath: String? = {
        let candidates = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }()

    /// Builds a standardized UTF-8 subprocess environment so BSD tools (`ps`, `lsof`, `nettop`)
    /// never fall back to the `C` locale (`vis`-escaping non-ASCII paths into `M-PM-...`) or a
    /// comma-decimal locale that would break numeric column parsing.
    static func subprocessEnvironment(extra: [String: String]? = nil) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["NO_COLOR"] = "1"
        env["LANG"] = "en_US.UTF-8"
        env["LC_CTYPE"] = "en_US.UTF-8"
        env["LC_ALL"] = "en_US.UTF-8"
        if let extra {
            for (k, v) in extra { env[k] = v }
        }
        return env
    }

    static func run(
        executable: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        timeoutSeconds: Double = 45
    ) async -> ShellResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.environment = subprocessEnvironment(extra: environment)

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                let lock = NSLock()
                var resumed = false
                let finish: (ShellResult) -> Void = { result in
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: result)
                }

                let timer = DispatchSource.makeTimerSource(queue: .global())
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    if process.isRunning {
                        process.terminate()
                    }
                    finish(ShellResult(stdout: "", stderr: "Timed out", exitCode: -1))
                }
                timer.resume()

                do {
                    try process.run()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    timer.cancel()
                    // Replace ill-formed byte sequences instead of returning nil so a single truncated multi-byte column
                    // (e.g. lsof's 9-byte COMMAND field) never discards the entire stdout/stderr buffer.
                    let stdout = String(decoding: outData, as: UTF8.self)
                    let stderr = String(decoding: errData, as: UTF8.self)
                    finish(ShellResult(stdout: stdout, stderr: stderr, exitCode: process.terminationStatus))
                } catch {
                    timer.cancel()
                    finish(ShellResult(stdout: "", stderr: error.localizedDescription, exitCode: -1))
                }
            }
        }
    }

    static func removeItem(atPath path: String, moveToTrash: Bool) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return false }
        let url = URL(fileURLWithPath: path)
        do {
            if moveToTrash {
                try fm.trashItem(at: url, resultingItemURL: nil)
            } else {
                try fm.removeItem(at: url)
            }
            return true
        } catch {
            // Fallback: try direct removal if trash failed on /private/var/folders
            if moveToTrash && path.hasPrefix("/private/var/folders") {
                do {
                    try fm.removeItem(at: url)
                    return true
                } catch {
                    return false
                }
            }
            return false
        }
    }

    @MainActor
    static func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @MainActor
    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    static func hasFullDiskAccess() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let probePaths = [
            "\(home)/Library/Safari/Bookmarks.plist",
            "\(home)/Library/Safari",
            "/Library/Application Support/com.apple.TCC/TCC.db"
        ]
        for p in probePaths {
            if FileManager.default.isReadableFile(atPath: p) {
                return true
            }
        }
        return false
    }

    /// Fast, symlink-safe allocated size calculation for a file or directory.
    static func itemSize(atPath path: String) -> Int64 {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]) else {
            return 0
        }
        if values.isSymbolicLink == true {
            return 0
        }
        if values.isDirectory != true {
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let rv = try? fileURL.resourceValues(forKeys: Set(keys)) else { continue }
            if rv.isSymbolicLink == true { continue }
            if rv.isRegularFile == true {
                total += Int64(rv.totalFileAllocatedSize ?? rv.fileAllocatedSize ?? rv.fileSize ?? 0)
            }
        }
        return total
    }

    /// Deep size calculation including app packages (for .app bundles and deep folders).
    static func deepSize(atPath path: String) -> Int64 {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]) else {
            return 0
        }
        if values.isSymbolicLink == true { return 0 }
        if values.isDirectory != true {
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let rv = try? fileURL.resourceValues(forKeys: Set(keys)) else { continue }
            if rv.isSymbolicLink == true { continue }
            if rv.isRegularFile == true {
                total += Int64(rv.totalFileAllocatedSize ?? rv.fileAllocatedSize ?? rv.fileSize ?? 0)
            }
        }
        return total
    }

    static func displayPath(_ fullPath: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if fullPath.hasPrefix(home) {
            return "~" + fullPath.dropFirst(home.count)
        }
        return fullPath
    }
}
