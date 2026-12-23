import AppKit

/// Quits browsers before their caches are cleaned and opens them again.
struct BrowserRestarter: Sendable {
    /// Quits apps by their processes and bundle identifiers, returns the ones that are closed now.
    var quit: @Sendable (_ processes: Set<pid_t>, _ bundleIDs: [String]) async -> Set<URL>
    var open: @Sendable (_ app: URL, _ arguments: [String]) -> Void

    static let system = BrowserRestarter(
        quit: { processes, bundleIDs in
            let identifiers = Set(bundleIDs.map { $0.lowercased() })
            let apps = await MainActor.run {
                running(processes, identifiers).reduce(into: [pid_t: URL]()) { apps, app in
                    apps[app.processIdentifier] = app.bundleURL
                    app.terminate()
                }
            }
            // A browser may ask about a download or an unsent form, so there is time to answer. It is never forced to quit.
            var left = Set(apps.keys)
            for _ in 0..<150 where !left.isEmpty {
                try? await Task.sleep(nanoseconds: 200_000_000)
                left = await MainActor.run { Set(running(processes, identifiers).map(\.processIdentifier)) }
            }
            return Set(apps.filter { !left.contains($0.key) }.values)
        },
        open: { app, arguments in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.arguments = arguments
            NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        }
    )

    @MainActor
    private static func running(_ processes: Set<pid_t>, _ identifiers: Set<String>) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && (processes.contains($0.processIdentifier) || identifiers.contains($0.bundleIdentifier?.lowercased() ?? ""))
        }
    }
}
