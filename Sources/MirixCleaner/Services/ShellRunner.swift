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
        if env["HOME"]?.isEmpty ?? true {
            env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        }
        if env["USER"]?.isEmpty ?? true {
            env["USER"] = NSUserName()
        }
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
        final class ProcessBox: @unchecked Sendable {
            private let lock = NSLock()
            private var process: Process?
            private var cancelled = false

            func attach(_ proc: Process) -> Bool {
                lock.withLock {
                    if cancelled { return false }
                    process = proc
                    return true
                }
            }

            func cancel() {
                let proc: Process? = lock.withLock {
                    cancelled = true
                    return process
                }
                if let proc, proc.isRunning {
                    proc.terminate()
                }
            }
        }

        let box = ProcessBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: executable)
                    process.arguments = arguments
                    process.environment = subprocessEnvironment(extra: environment)

                    guard box.attach(process) else {
                        continuation.resume(returning: ShellResult(stdout: "", stderr: "Cancelled", exitCode: -1))
                        return
                    }

                    let outPipe = Pipe()
                    let errPipe = Pipe()
                    process.standardInput = FileHandle.nullDevice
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
                        // Drain stdout and stderr concurrently before waitUntilExit to prevent 64 KB pipe deadlocks.
                        let group = DispatchGroup()
                        var outData = Data()
                        var errData = Data()
                        group.enter()
                        DispatchQueue.global(qos: .userInitiated).async {
                            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                            group.leave()
                        }
                        group.enter()
                        DispatchQueue.global(qos: .userInitiated).async {
                            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                            group.leave()
                        }
                        group.wait()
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
        } onCancel: {
            box.cancel()
        }
    }

    /// Strips ANSI CSI and OSC escape sequences (including Mole's OSC 7501 status frames).
    static func stripANSI(_ raw: String) -> String {
        let withoutOSC = raw.replacingOccurrences(
            of: #"\u{001B}\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\)"#,
            with: "",
            options: .regularExpression
        )
        return withoutOSC.replacingOccurrences(
            of: #"\u{001B}\[[0-9;?]*[A-Za-z]"#,
            with: "",
            options: .regularExpression
        )
    }

    /// Parses decimal human byte strings (`4KB`, `149.3MB`, `9.62GB`, `1.2TB`, `12B`).
    static func parseHumanBytesIfValid(_ raw: String) -> Int64? {
        let s = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "+", with: "")
        let units: [(String, Double)] = [
            ("TB", 1_000_000_000_000),
            ("GB", 1_000_000_000),
            ("MB", 1_000_000),
            ("KB", 1_000),
            ("B", 1)
        ]
        for (suffix, mult) in units {
            if s.uppercased().hasSuffix(suffix) {
                let numStr = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                if let val = Double(numStr), val >= 0 {
                    return Int64(val * mult)
                }
            }
        }
        return nil
    }

    /// Rejects path traversal components and critical root/user directories before any removal or dry-run acceptance.
    static func isSafeRemovalPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.contains("\0") else { return false }
        let rawComponents = path.split(separator: "/")
        if rawComponents.contains("..") || rawComponents.contains(".") {
            return false
        }
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        let home = URL(fileURLWithPath: FileManager.default.homeDirectoryForCurrentUser.path).standardizedFileURL.path
        let protectedRoots: Set<String> = [
            "/", "/System", "/Applications", "/Library", "/Users",
            "/usr", "/bin", "/sbin", "/var", "/private", "/private/var", "/etc", "/tmp", "/private/tmp",
            home,
            "\(home)/Library",
            "\(home)/Library/Application Support",
            "\(home)/Library/Caches",
            "\(home)/Library/Preferences",
            "\(home)/Library/Containers",
            "\(home)/Library/Group Containers",
            "\(home)/Library/LaunchAgents",
            "\(home)/Desktop",
            "\(home)/Documents",
            "\(home)/Downloads",
            "\(home)/Applications",
            "\(home)/.Trash"
        ]
        return !protectedRoots.contains(normalized)
    }

    static func removeItem(atPath path: String, moveToTrash: Bool) -> Bool {
        guard isSafeRemovalPath(path) else { return false }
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
