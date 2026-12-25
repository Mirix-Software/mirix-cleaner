import Foundation
import AppKit

struct ShellResult: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

enum ShellRunner {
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
                    autoreleasepool {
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
                        defer {
                            try? outPipe.fileHandleForReading.close()
                            try? errPipe.fileHandleForReading.close()
                        }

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
                                let pid = process.processIdentifier
                                if pid > 0 {
                                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
                                        if process.isRunning {
                                            _ = kill(pid, SIGKILL)
                                        }
                                    }
                                }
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
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// Strips ANSI CSI and OSC escape sequences.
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
        let lower = normalized.lowercased()
        let home = URL(fileURLWithPath: FileManager.default.homeDirectoryForCurrentUser.path).standardizedFileURL.path
        let protectedRoots: Set<String> = Set([
            "/", "/System", "/Applications", "/Library",
            "/Library/Application Support",
            "/Library/Caches",
            "/Library/Preferences",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons",
            "/Library/PrivilegedHelperTools",
            "/Users",
            "/Volumes",
            "/usr", "/usr/local", "/usr/local/bin", "/usr/local/Caskroom",
            "/opt/homebrew", "/opt/homebrew/bin", "/opt/homebrew/Caskroom",
            "/bin", "/sbin", "/var", "/private", "/private/var", "/etc", "/private/etc", "/tmp", "/private/tmp",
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
            "\(home)/.Trash",
            "\(home)/.config",
            "\(home)/.cache",
            "\(home)/.local",
            "\(home)/.local/share",
            "\(home)/.ssh",
            "\(home)/.gnupg",
            "\(home)/.claude",
            "\(home)/.claude.json",
            "\(home)/claude",
            "\(home)/.t3",
            "\(home)/.codex",
            "\(home)/.gemini",
            "\(home)/Library/HTTPStorages",
            "\(home)/Library/WebKit",
            "\(home)/Library/Application Scripts",
            "\(home)/Library/Preferences/ByHost",
            "\(home)/Library/Logs",
            "\(home)/Library/Saved Application State"
        ].map { $0.lowercased() })
        guard !protectedRoots.contains(lower) else { return false }

        func isEqualOrUnder(_ root: String) -> Bool {
            lower == root || lower.hasPrefix(root + "/")
        }

        let protectedSubtrees = [
            "/system",
            "/bin",
            "/sbin",
            "/dev",
            "/etc",
            "/private/etc",
            "/library/keychains",
            "/library/extensions",
            "/var/db",
            "/private/var/db",
            "/var/root",
            "/private/var/root"
        ]
        if protectedSubtrees.contains(where: { isEqualOrUnder($0) }) {
            return false
        }
        if isEqualOrUnder("/usr") && !lower.hasPrefix("/usr/local/") {
            return false
        }
        if isEqualOrUnder("/library/apple")
            && !isEqualOrUnder("/library/apple/usr/share/rosetta/rosetta_update_bundle") {
            return false
        }
        return true
    }

    static func removeItemReturningTrashedPath(atPath path: String, moveToTrash: Bool) -> (removed: Bool, trashedPath: String?) {
        guard isSafeRemovalPath(path) else { return (false, nil) }
        var st = stat()
        guard lstat(path, &st) == 0 else { return (false, nil) }
        let url = URL(fileURLWithPath: path, isDirectory: (st.st_mode & S_IFMT) == S_IFDIR)
        let fm = FileManager.default
        do {
            if moveToTrash {
                var trashedURL: NSURL?
                try fm.trashItem(at: url, resultingItemURL: &trashedURL)
                return (true, trashedURL?.path)
            } else {
                try fm.removeItem(at: url)
                return (true, nil)
            }
        } catch {
            // Fallback: try direct removal if trash failed on /private/var/folders or /var/folders
            if moveToTrash && (path.hasPrefix("/private/var/folders/") || path.hasPrefix("/var/folders/")) {
                do {
                    try fm.removeItem(at: url)
                    return (true, nil)
                } catch {
                    return (false, nil)
                }
            }
            return (false, nil)
        }
    }

    static func removeItem(atPath path: String, moveToTrash: Bool) -> Bool {
        removeItemReturningTrashedPath(atPath: path, moveToTrash: moveToTrash).removed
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

    /// Removes what macOS remembers about the disk access of this app. The app stays on the list in System Settings, turned off.
    static func forgetFullDiskAccess() async {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        _ = await run(executable: "/usr/bin/tccutil", arguments: ["reset", "SystemPolicyAllFiles", bundleID], timeoutSeconds: 10)
        // macOS puts an app on the list when it is refused a protected folder. The answer is remembered for a running
        // process, so a new one asks on behalf of the app.
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path
        _ = await run(executable: "/bin/ls", arguments: [trash], timeoutSeconds: 10)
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

    /// Fast, symlink-safe allocated size calculation for a file or directory powered by native Darwin `getattrlistbulk(2)`.
    static func itemSize(atPath path: String) -> Int64 {
        FastDiskScanner.directorySizeSingleThread(atPath: path)
    }

    /// Deep size calculation including app packages (for `.app` bundles and deep folders) via native `getattrlistbulk(2)`.
    static func deepSize(atPath path: String) -> Int64 {
        FastDiskScanner.directorySizeSingleThread(atPath: path)
    }

    static func displayPath(_ fullPath: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if fullPath == home { return "~" }
        if fullPath.hasPrefix(home + "/") { return "~" + fullPath.dropFirst(home.count) }
        return fullPath
    }
}
