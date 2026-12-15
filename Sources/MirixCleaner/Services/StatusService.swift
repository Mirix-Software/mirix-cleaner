import Foundation
import AppKit
import CoreAudio
import CoreWLAN
import IOKit
import IOKit.ps
import Darwin

@_silgen_name("IOPSCopyPowerSourcesByType")
private func _IOPSCopyPowerSourcesByType(_ type: Int32) -> Unmanaged<CFTypeRef>?

struct SmartBatteryTelemetry: Sendable {
    var cycleCount: Int = 0
    var fullChargeCapacityMAh: Int = 0
    var designCapacityMAh: Int = 0
    var temperatureC: Double = 0
    var batteryPowerW: Double = 0
    var systemPowerW: Double = 0
    var inputVoltageV: Double = 0
    var inputCurrentA: Double = 0
    var inputPowerW: Double = 0
    var adapterRatedWatts: Int = 0
    var externalConnected: Bool = false
    var isCharging: Bool = false
    var fullyCharged: Bool = false
    var currentPercent: Double = 100
}

struct SMCFanReading: Codable, Sendable {
    let index: Int
    let rpm: Double
    let min: Double
    let max: Double
    let target: Double
    let mode: Int
}

struct SMCSnapshot: Codable, Sendable {
    let cpuTemp: Double
    let gpuTemp: Double
    let storageTemp: Double?
    let airflowTemp: Double?
    let wifiTemp: Double?
    let systemPower: Double
    let cpuPower: Double?
    let fanCount: Int
    let ftst: Int
    let fans: [SMCFanReading]

    enum CodingKeys: String, CodingKey {
        case cpuTemp = "cpu_temp"
        case gpuTemp = "gpu_temp"
        case storageTemp = "storage_temp"
        case airflowTemp = "airflow_temp"
        case wifiTemp = "wifi_temp"
        case systemPower = "system_power"
        case cpuPower = "cpu_power"
        case fanCount = "fan_count"
        case ftst, fans
    }

    var averageRPM: Int {
        guard !fans.isEmpty else { return 0 }
        return Int((fans.reduce(0.0) { $0 + $1.rpm } / Double(fans.count)).rounded())
    }

    var loadPercent: Int {
        guard !fans.isEmpty else { return 0 }
        let ratios = fans.compactMap { f -> Double? in
            guard f.max > 0 else { return nil }
            return min(1.0, max(0.0, f.rpm / f.max))
        }
        guard !ratios.isEmpty else { return 0 }
        return Int((ratios.reduce(0.0, +) / Double(ratios.count) * 100.0).rounded())
    }

    var isManualOverride: Bool {
        ftst == 1 || fans.contains { $0.mode == 1 }
    }
}

final class StatusService: @unchecked Sendable {
    static var smcHelperPath: String? {
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent().path {
            let p = "\(execDir)/mirix-smc"
            if FileManager.default.isExecutableFile(atPath: p) {
                return p
            }
        }
        return nil
    }

    static func readSMCSnapshot() async -> SMCSnapshot? {
        if let direct = NativeSMCReader.shared.readSnapshot() {
            return direct
        }
        guard let helper = smcHelperPath else { return nil }
        let res = await ShellRunner.run(executable: helper, arguments: ["read"], timeoutSeconds: 3)
        guard res.exitCode == 0, let data = res.stdout.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SMCSnapshot.self, from: data)
    }

    /// Applies real SMC fan speed mode (`auto`, `cool`, `max`) using macOS native administrator authorization prompt.
    static func applyFanPreset(_ preset: FanPreset) async -> (ok: Bool, message: String) {
        guard let helper = smcHelperPath else {
            return (false, "SMC helper missing")
        }
        let mode = preset.rawValue.lowercased()
        let escaped = helper.replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\\\"\(escaped)\\\" set \(mode)\" with administrator privileges"
        let res = await ShellRunner.run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeoutSeconds: 60)
        if res.exitCode == 0 {
            switch preset {
            case .auto: return (true, "Managed by macOS")
            case .cool: return (true, "Cool override (~58%)")
            case .max: return (true, "Max cooling (100%)")
            }
        }
        if res.stderr.localizedCaseInsensitiveContains("cancel") {
            return (false, "Authorization cancelled")
        }
        return (false, "SMC write failed")
    }
    private var watchProcess: Process?
    private let lock = NSLock()

    func startStreaming(
        intervalSeconds: Int = 2,
        onSnapshot: @escaping @Sendable (StatusSnapshot) -> Void
    ) {
        stopStreaming()
        guard let mo = ShellRunner.moPath else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: mo)
        proc.arguments = ["status", "--watch", "--interval", "\(max(1, intervalSeconds))s"]

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["NO_COLOR"] = "1"
        proc.environment = env

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()

        let bufferLock = NSLock()
        var lineBuffer = Data()
        let decoder = JSONDecoder()

        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            bufferLock.lock()
            lineBuffer.append(chunk)
            while let nlIndex = lineBuffer.firstIndex(of: 0x0A) {
                let lineData = lineBuffer.subdata(in: 0..<nlIndex)
                lineBuffer.removeSubrange(0...nlIndex)
                if !lineData.isEmpty, let snapshot = try? decoder.decode(StatusSnapshot.self, from: lineData) {
                    onSnapshot(snapshot)
                }
            }
            bufferLock.unlock()
        }

        lock.lock()
        watchProcess = proc
        lock.unlock()

        DispatchQueue.global(qos: .utility).async {
            do {
                try proc.run()
            } catch {
                // Silent fallback handled by caller
            }
        }
    }

    func fetchSingleSnapshot() async -> StatusSnapshot? {
        guard let mo = ShellRunner.moPath else { return nil }
        let res = await ShellRunner.run(executable: mo, arguments: ["status", "--json"], timeoutSeconds: 15)
        guard res.exitCode == 0, let data = res.stdout.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(StatusSnapshot.self, from: data)
    }

    func fetchHistoryStats() async -> CleanHistoryStats {
        var stats = CleanHistoryStats()
        if let mo = ShellRunner.moPath {
            let res = await ShellRunner.run(executable: mo, arguments: ["history", "--json"], timeoutSeconds: 10)
            if res.exitCode == 0, let data = res.stdout.data(using: .utf8),
               let payload = try? JSONDecoder().decode(MoleHistoryPayload.self, from: data) {
                stats.totalCleanedBytes = (payload.totalCleanedKB ?? 0) * 1024
                if let entries = payload.entries {
                    stats.uninstalledCount = entries.filter { ($0.path ?? "").hasSuffix(".app") }.count
                }
            }
        }
        let ud = UserDefaults.standard
        stats.totalCleanedBytes += Int64(ud.integer(forKey: "mirix.extraCleanedBytes"))
        stats.uninstalledCount += ud.integer(forKey: "mirix.extraUninstalledCount")
        stats.optimizedCount += ud.integer(forKey: "mirix.optimizedCount")
        return stats
    }

    func stopStreaming() {
        lock.lock()
        defer { lock.unlock() }
        if let proc = watchProcess {
            (proc.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            if proc.isRunning {
                proc.terminate()
            }
        }
        watchProcess = nil
    }

    @MainActor
    static let systemDaemonGearIcon: NSImage = {
        let settingsPath = "/System/Applications/System Settings.app"
        if FileManager.default.fileExists(atPath: settingsPath) {
            return NSWorkspace.shared.icon(forFile: settingsPath)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }()

    @MainActor
    static func iconForProcess(pid: Int, name: String) -> NSImage {
        if pid > 0, let validPid = pid_t(exactly: pid) {
            if let running = NSRunningApplication(processIdentifier: validPid) {
                if running.activationPolicy == .regular, let icon = running.icon {
                    return icon
                }
                let candidatePath = running.bundleURL?.path ?? executablePath(pid: validPid)
                if let candidatePath,
                   let bundlePath = outerAppBundlePath(from: candidatePath),
                   FileManager.default.fileExists(atPath: bundlePath) {
                    return NSWorkspace.shared.icon(forFile: bundlePath)
                }
                if let icon = running.icon {
                    return icon
                }
            } else if let execPath = executablePath(pid: validPid),
                      let bundlePath = outerAppBundlePath(from: execPath),
                      FileManager.default.fileExists(atPath: bundlePath) {
                return NSWorkspace.shared.icon(forFile: bundlePath)
            }
        }
        let low = name.lowercased()
        if low == "finder" {
            return NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
        }
        if low.hasPrefix("mds") || low == "spotlight" {
            return NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Spotlight.app")
        }
        if low == "systemuiserver" {
            return NSWorkspace.shared.icon(for: .applicationBundle)
        }
        let candidates = [
            "/Applications/\(name).app",
            "/System/Applications/\(name).app",
            "/System/Library/CoreServices/\(name).app"
        ]
        for c in candidates where FileManager.default.fileExists(atPath: c) {
            return NSWorkspace.shared.icon(forFile: c)
        }
        // Native macOS metallic gear icon for WindowServer and background daemons (exact match to Mole!)
        return systemDaemonGearIcon
    }

    /// Reads full live AppleSmartBattery + PowerTelemetryData directly via IOKit (<1ms, no sudo).
    static func readSmartBatteryTelemetry() -> SmartBatteryTelemetry {
        var t = SmartBatteryTelemetry()
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return t }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = propsRef?.takeRetainedValue() as? [String: Any] else {
            return t
        }

        t.cycleCount = (dict["CycleCount"] as? Int) ?? 0
        t.fullChargeCapacityMAh = (dict["AppleRawMaxCapacity"] as? Int) ?? 0
        t.designCapacityMAh = (dict["DesignCapacity"] as? Int) ?? 0
        t.externalConnected = (dict["ExternalConnected"] as? Bool) ?? false
        t.isCharging = (dict["IsCharging"] as? Bool) ?? false
        t.fullyCharged = (dict["FullyCharged"] as? Bool) ?? false
        if let cur = dict["CurrentCapacity"] as? Int, let mx = dict["MaxCapacity"] as? Int, mx > 0 {
            t.currentPercent = min(100, max(0, Double(cur) / Double(mx) * 100.0))
        }

        if let vTemp = dict["VirtualTemperature"] as? Int, vTemp > 0 {
            t.temperatureC = Double(vTemp) / 100.0
        } else if let rawTemp = dict["Temperature"] as? Int, rawTemp > 0 {
            t.temperatureC = Double(rawTemp) / 100.0
        }

        if let adapter = dict["AdapterDetails"] as? [String: Any],
           let watts = adapter["Watts"] as? Int {
            t.adapterRatedWatts = watts
        }

        if let ptd = dict["PowerTelemetryData"] as? [String: Any] {
            if let sysLoad = ptd["SystemLoad"] as? NSNumber {
                t.systemPowerW = sysLoad.doubleValue / 1000.0
            }
            if let sysIn = ptd["SystemPowerIn"] as? NSNumber {
                t.inputPowerW = sysIn.doubleValue / 1000.0
            }
            if let vIn = ptd["SystemVoltageIn"] as? NSNumber {
                t.inputVoltageV = vIn.doubleValue / 1000.0
            }
            if let cIn = ptd["SystemCurrentIn"] as? NSNumber {
                t.inputCurrentA = cIn.doubleValue / 1000.0
            }
            if let batP = ptd["BatteryPower"] as? NSNumber {
                // Signed 64-bit mW value
                let signed = Int64(bitPattern: batP.uint64Value)
                t.batteryPowerW = abs(Double(signed)) / 1000.0
            }
        }
        return t
    }

    static func daemonSymbol(for name: String) -> (symbol: String, tint: UInt32) {
        let low = name.lowercased()
        if low.contains("windowserver") { return ("macwindow", 0x9AA5B4) }
        if low.contains("mds") || low.contains("spotlight") { return ("magnifyingglass", 0x6AA3F5) }
        if low.contains("disk") { return ("internaldrive", 0x9CA3AF) }
        if low.contains("audio") || low.contains("sound") { return ("speaker.wave.2", 0x8CA0B8) }
        if low.contains("net") || low.contains("vpn") || low.contains("wifi") { return ("network", 0x62C4E8) }
        return ("gearshape.fill", 0x8E939C)
    }

    /// Reads real AC power adapter state & wattage via IOKit.
    static func readPowerAdapterInfo() -> (isPluggedIn: Bool, adapterWatts: Int) {
        var plugged = false
        var watts = 0
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String? {
            plugged = (type == kIOPSACPowerValue)
        }
        if let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
           let w = details[kIOPSPowerAdapterWattsKey] as? Int {
            watts = w
            if w > 0 { plugged = true }
        }
        return (plugged, watts)
    }

    static func terminateProcess(pid: Int, force: Bool = false) -> Bool {
        guard pid > 1, let target = pid_t(exactly: pid), target != getpid() else {
            return false
        }
        if let app = NSRunningApplication(processIdentifier: target) {
            return force ? app.forceTerminate() : app.terminate()
        }
        let sig = force ? SIGKILL : SIGTERM
        return kill(target, sig) == 0
    }

    /// Checks whether any microphone/input audio device is actively running on macOS.
    static func isMicrophoneInUse() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return false }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceIDs) == noErr else {
            return false
        }

        for dev in deviceIDs {
            var inputScope = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            if AudioObjectGetPropertyDataSize(dev, &inputScope, 0, nil, &streamSize) != noErr || streamSize == 0 {
                continue
            }
            var runningAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var isRunning: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(dev, &runningAddr, 0, nil, &runSize, &isRunning) == noErr && isRunning != 0 {
                return true
            }
        }
        return false
    }

    /// Reads real Apple Silicon GPU utilization percentage via IOKit IOAccelerator (no sudo needed).
    static func readLiveGPUUtilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            var propsRef: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = propsRef?.takeRetainedValue() as? [String: Any],
               let perf = dict["PerformanceStatistics"] as? [String: Any] {
                if let util = perf["Device Utilization %"] as? NSNumber {
                    return util.doubleValue
                }
                if let util = perf["Renderer Utilization %"] as? NSNumber {
                    return util.doubleValue
                }
            }
        }
        return nil
    }

    private typealias ResponsiblePIDFunction = @convention(c) (pid_t) -> pid_t

    private static let responsiblePIDFn: ResponsiblePIDFunction? = {
        // Darwin RTLD_DEFAULT is ((void *) -2), which Swift does not import as a C macro.
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let sym = dlsym(rtldDefault, "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(sym, to: ResponsiblePIDFunction.self)
    }()

    private struct RunningAppMetadata: Sendable {
        let names: [Int: String]
        let regularPids: Set<Int>
        let bundlePathToApp: [String: (name: String, pid: Int)]
    }

    private struct ProcessGroupingInfo {
        let pid: Int
        let ppid: Int
        let comm: String
    }

    private struct ResolvedProcessGroup {
        let name: String
        let representativePid: Int
        let isAppBundle: Bool
    }

    private static func captureRunningAppMetadata() async -> RunningAppMetadata {
        await MainActor.run {
            var names: [Int: String] = [:]
            var regularPids: Set<Int> = []
            var bundlePathToApp: [String: (name: String, pid: Int)] = [:]
            for app in NSWorkspace.shared.runningApplications {
                let rawPid = app.processIdentifier
                guard rawPid > 0 else { continue }
                let pid = Int(rawPid)
                let isRegular = app.activationPolicy == .regular
                if isRegular {
                    regularPids.insert(pid)
                }
                if let name = app.localizedName, !name.isEmpty {
                    names[pid] = name
                    if let bundlePath = app.bundleURL?.path, bundlePath.hasSuffix(".app") {
                        // Prefer regular foreground GUI app when multiple processes share a bundle
                        if isRegular || bundlePathToApp[bundlePath] == nil {
                            bundlePathToApp[bundlePath] = (name, pid)
                        }
                    }
                }
            }
            return RunningAppMetadata(names: names, regularPids: regularPids, bundlePathToApp: bundlePathToApp)
        }
    }

    /// Resolves the root responsible PID for macOS XPC services, Virtualization VMs, and WebKit/AutoFill helpers
    /// (which launchd spawns with ppid=1 rather than under the host app's PID), stopping at any `.regular` GUI app
    /// so foreground apps launched from terminals/IDEs are never swallowed into the launcher.
    private static func responsiblePID(for pid: Int, stopAt regularAppPids: Set<Int>) -> Int? {
        guard let fn = responsiblePIDFn, pid > 1, pid_t(exactly: pid) != nil else { return nil }
        var cur = pid
        var visited: Set<Int> = [pid]
        for _ in 0..<4 {
            guard let curPid = pid_t(exactly: cur) else { break }
            let next = Int(fn(curPid))
            if next <= 1 || next == cur || visited.contains(next) {
                break
            }
            visited.insert(next)
            cur = next
            if regularAppPids.contains(cur) {
                break
            }
        }
        return cur == pid ? nil : cur
    }

    private static func resolveBundleGroup(
        from comm: String,
        fallbackPid: Int,
        appMeta: RunningAppMetadata
    ) -> ResolvedProcessGroup? {
        guard let bundlePath = outerAppBundlePath(from: comm) else { return nil }
        if let gui = appMeta.bundlePathToApp[bundlePath] {
            return ResolvedProcessGroup(name: gui.name, representativePid: gui.pid, isAppBundle: true)
        }
        if let bundleName = appBundleName(from: comm) {
            return ResolvedProcessGroup(name: bundleName, representativePid: fallbackPid, isAppBundle: true)
        }
        return nil
    }

    private static func resolveOwnerChain(
        startingAt startPid: Int,
        allowDaemonFallback: Bool,
        byPid: [Int: ProcessGroupingInfo],
        appMeta: RunningAppMetadata
    ) -> ResolvedProcessGroup? {
        var cur = startPid
        var visited: Set<Int> = []
        for _ in 0..<4 {
            guard cur > 1, !visited.contains(cur) else { break }
            visited.insert(cur)

            if let appName = appMeta.names[cur] {
                if !appMeta.regularPids.contains(cur) {
                    let rawComm = byPid[cur]?.comm ?? ""
                    if let bundleMatch = resolveBundleGroup(from: rawComm, fallbackPid: cur, appMeta: appMeta) {
                        return bundleMatch
                    }
                    if !rawComm.contains(".app/"),
                       let validPid = pid_t(exactly: cur),
                       let fullPath = executablePath(pid: validPid),
                       let bundleMatch = resolveBundleGroup(from: fullPath, fallbackPid: cur, appMeta: appMeta) {
                        return bundleMatch
                    }
                }
                return ResolvedProcessGroup(name: appName, representativePid: cur, isAppBundle: true)
            }

            let rawComm = byPid[cur]?.comm ?? ""
            if !rawComm.isEmpty, let bundleMatch = resolveBundleGroup(from: rawComm, fallbackPid: cur, appMeta: appMeta) {
                return bundleMatch
            }
            if !rawComm.contains(".app/"),
               let validPid = pid_t(exactly: cur),
               let fullPath = executablePath(pid: validPid),
               let bundleMatch = resolveBundleGroup(from: fullPath, fallbackPid: cur, appMeta: appMeta) {
                return bundleMatch
            }

            if let parent = byPid[cur] {
                cur = parent.ppid
            } else {
                break
            }
        }
        if allowDaemonFallback, startPid > 1 {
            let comm = byPid[startPid]?.comm ?? (pid_t(exactly: startPid).flatMap { executablePath(pid: $0) } ?? "")
            if !comm.isEmpty {
                return ResolvedProcessGroup(
                    name: (comm as NSString).lastPathComponent,
                    representativePid: startPid,
                    isAppBundle: false
                )
            }
        }
        return nil
    }

    /// Shared process grouping resolver used by both `fetchRichTopProcesses` and `inspectProcessDetail`.
    /// Priority:
    /// 1. Foreground `.regular` GUI apps always own themselves.
    /// 2. Executables inside an outer `.app/` bundle (helpers, menu-bar `.accessory` apps, bundled daemons) group with that `.app`.
    /// 3. Direct non-`.app` children (`ppid > 1`) walk `ppid` up to their enclosing GUI app.
    /// 4. launchd-hosted macOS XPC services (`ppid == 1`, e.g. Virtualization VM, WebKit, AutoFill, Open/Save panels) and orphaned helpers resolve via `responsibility_get_pid_responsible_for_pid`.
    private static func resolveProcessGroup(
        pid: Int,
        ppid: Int,
        comm: String,
        byPid: [Int: ProcessGroupingInfo],
        appMeta: RunningAppMetadata
    ) -> ResolvedProcessGroup {
        if appMeta.regularPids.contains(pid), let appName = appMeta.names[pid] {
            return ResolvedProcessGroup(name: appName, representativePid: pid, isAppBundle: true)
        }
        if let bundleMatch = resolveBundleGroup(from: comm, fallbackPid: pid, appMeta: appMeta) {
            return bundleMatch
        }
        if ppid > 1,
           let ancestor = resolveOwnerChain(startingAt: ppid, allowDaemonFallback: false, byPid: byPid, appMeta: appMeta) {
            return ancestor
        }
        if let respPid = responsiblePID(for: pid, stopAt: appMeta.regularPids) {
            let isXPCService = comm.contains(".xpc/") || comm.contains(".appex/")
            if let owner = resolveOwnerChain(startingAt: respPid, allowDaemonFallback: isXPCService, byPid: byPid, appMeta: appMeta) {
                return owner
            }
        }
        if let appName = appMeta.names[pid] {
            return ResolvedProcessGroup(name: appName, representativePid: pid, isAppBundle: true)
        }
        return ResolvedProcessGroup(
            name: (comm as NSString).lastPathComponent,
            representativePid: pid,
            isAppBundle: false
        )
    }

    /// Reads grouped processes using macOS real physical memory footprint (`phys_footprint`, same as Activity Monitor & Mole)
    /// and merges helper subprocesses and launchd-hosted XPC services under their responsible parent application.
    static func fetchRichTopProcesses(limit: Int = 300) async -> (totalGrouped: Int, processes: [ProcessMetric]) {
        let appMeta = await captureRunningAppMetadata()
        let runningApps = appMeta.names
        let regularAppPids = appMeta.regularPids

        let res = await ShellRunner.run(
            executable: "/bin/ps",
            arguments: ["-axo", "pid=,ppid=,rss=,%cpu=,comm="],
            timeoutSeconds: 4
        )
        guard res.exitCode == 0 else { return (0, []) }

        struct RawProc {
            let pid: Int
            let ppid: Int
            let rssBytes: Int64
            let cpu: Double
            let comm: String
        }

        var rawList: [RawProc] = []
        var byPid: [Int: ProcessGroupingInfo] = [:]
        for line in res.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 4, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 5,
                  let pid = Int(parts[0]), pid > 0,
                  let ppid = Int(parts[1]),
                  let rssKB = Int64(parts[2]),
                  let cpu = Double(parts[3]) else { continue }
            let comm = String(parts[4]).trimmingCharacters(in: .whitespaces)
            rawList.append(RawProc(pid: pid, ppid: ppid, rssBytes: rssKB * 1024, cpu: cpu, comm: comm))
            byPid[pid] = ProcessGroupingInfo(pid: pid, ppid: ppid, comm: comm)
        }

        struct Agg {
            var pid: Int
            var ppid: Int
            var name: String
            var secondaryName: String?
            var cpu: Double
            var memBytes: Int64
            var isApp: Bool
            var hasLiveGUIPid: Bool
            var hasRegularPid: Bool
            var count: Int
        }

        var grouped: [String: Agg] = [:]
        for proc in rawList {
            let resolved = resolveProcessGroup(
                pid: proc.pid,
                ppid: proc.ppid,
                comm: proc.comm,
                byPid: byPid,
                appMeta: appMeta
            )
            let name = resolved.name
            let repPid = resolved.representativePid
            let repPpid = byPid[repPid]?.ppid ?? proc.ppid
            let physMem = pid_t(exactly: proc.pid).flatMap { physicalFootprint(pid: $0) } ?? proc.rssBytes
            let hasLiveGUI = runningApps[repPid] != nil
            let isRegularRep = regularAppPids.contains(repPid)
            let isApp = hasLiveGUI || resolved.isAppBundle
            let isPrimaryAppRow = (proc.pid == repPid) && (runningApps[proc.pid] != nil)
            let baseComm = (proc.comm as NSString).lastPathComponent
            let normName = name.lowercased().replacingOccurrences(of: " ", with: "")
            let normBase = baseComm.lowercased().replacingOccurrences(of: " ", with: "")
            // Only attach secondaryName from the GUI app's own primary process (never child helpers/CLI/XPC services)
            let sec: String? = (isPrimaryAppRow
                && normBase != normName
                && !baseComm.contains("Helper")
                && !baseComm.hasPrefix("com.apple.")
                && baseComm.count <= 22) ? baseComm : nil

            if var existing = grouped[name] {
                existing.cpu += proc.cpu
                existing.memBytes += physMem
                existing.count += 1
                if isApp {
                    existing.isApp = true
                }
                if isRegularRep && !existing.hasRegularPid {
                    existing.pid = repPid
                    existing.ppid = repPpid
                    existing.hasLiveGUIPid = true
                    existing.hasRegularPid = true
                    existing.secondaryName = sec
                } else if hasLiveGUI && !existing.hasLiveGUIPid {
                    existing.pid = repPid
                    existing.ppid = repPpid
                    existing.hasLiveGUIPid = true
                    if existing.secondaryName == nil, let sec { existing.secondaryName = sec }
                } else if !existing.hasLiveGUIPid && (proc.pid == existing.ppid || (proc.ppid == 1 && existing.ppid != 1)) {
                    // For headless .app bundles, prefer the root daemon PID over a child helper PID
                    existing.pid = proc.pid
                    existing.ppid = proc.ppid
                } else if existing.pid == proc.pid && existing.secondaryName == nil, let sec {
                    existing.secondaryName = sec
                }
                grouped[name] = existing
            } else {
                grouped[name] = Agg(
                    pid: repPid,
                    ppid: repPpid,
                    name: name,
                    secondaryName: sec,
                    cpu: proc.cpu,
                    memBytes: physMem,
                    isApp: isApp,
                    hasLiveGUIPid: hasLiveGUI,
                    hasRegularPid: isRegularRep,
                    count: 1
                )
            }
        }

        // Keep user apps + notable active processes (~150-185 grouped rows, matching Mole's table density)
        let meaningful = grouped.values.filter { $0.isApp || $0.memBytes >= 14_000_000 || $0.cpu >= 0.4 }
        let sorted = meaningful.sorted { $0.memBytes > $1.memBytes }

        let top = sorted.prefix(limit).map { agg -> ProcessMetric in
            let pwr: Double? = (agg.cpu > 0.01 || agg.isApp) ? (agg.cpu * 1.15) : nil
            return ProcessMetric(
                pid: agg.pid,
                ppid: agg.ppid,
                name: agg.name,
                secondaryName: agg.secondaryName,
                command: agg.name,
                cpu: agg.cpu,
                memory: 0,
                memoryBytes: agg.memBytes,
                childCount: agg.count,
                powerImpact: pwr
            )
        }
        return (meaningful.count, Array(top))
    }

    // MARK: - Fast Native 1s Hardware Telemetry (Zero Subprocess Overhead)

    static func sysctlString(_ name: String) -> String {
        var size: size_t = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return "" }
        return String(cString: buf)
    }

    /// Reads exact App Memory, Wired Memory, Compressed Memory, and pressure via Mach host_statistics64 (<0.1ms).
    static func readMemoryBreakdown() -> MemoryBreakdown {
        var out = MemoryBreakdown()
        var memSize: UInt64 = 0
        var memLen = MemoryLayout<UInt64>.size
        if sysctlbyname("hw.memsize", &memSize, &memLen, nil, 0) == 0 {
            out.totalBytes = Int64(memSize)
        }

        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let ps = Int64(pageSize > 0 ? pageSize : 16384)

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, rebound, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let internalPages = Int64(vmStats.internal_page_count)
            let purgeablePages = Int64(vmStats.purgeable_count)
            let appPages = max(0, internalPages - purgeablePages)
            let wiredPages = Int64(vmStats.wire_count)
            let compressedPages = Int64(vmStats.compressor_page_count)

            out.appBytes = appPages * ps
            out.wiredBytes = wiredPages * ps
            out.compressedBytes = compressedPages * ps
            out.usedBytes = out.appBytes + out.wiredBytes + out.compressedBytes
            if out.totalBytes > 0 {
                out.usedPercent = min(100, max(0, Double(out.usedBytes) / Double(out.totalBytes) * 100.0))
            }
        }

        var pressureLevel: Int32 = 1
        var pLen = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressureLevel, &pLen, nil, 0) == 0 {
            switch pressureLevel {
            case 4: out.pressureLabel = "critical"
            case 2: out.pressureLabel = "warn"
            default: out.pressureLabel = "normal"
            }
        }
        return out
    }

    /// Reads raw cumulative en0 RX/TX bytes, local IPv4, and active VPN utun interface via getifaddrs (<0.1ms).
    static func readLiveNetworkCounters() -> (rxBytes: UInt64, txBytes: UInt64, ipv4: String, vpnActive: Bool) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            return (0, 0, "—", false)
        }
        defer { freeifaddrs(ifaddr) }

        var rx: UInt64 = 0
        var tx: UInt64 = 0
        var ipv4 = "—"
        var vpnActive = false

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let iface = cur.pointee
            let name = String(cString: iface.ifa_name)
            let flags = Int32(iface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0

            if let addr = iface.ifa_addr {
                let family = addr.pointee.sa_family
                if family == UInt8(AF_LINK), name == "en0", let data = iface.ifa_data {
                    let ifData = data.assumingMemoryBound(to: if_data.self).pointee
                    rx = UInt64(ifData.ifi_ibytes)
                    tx = UInt64(ifData.ifi_obytes)
                } else if family == UInt8(AF_INET) {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: host)
                        if name == "en0" {
                            ipv4 = ip
                        } else if name.hasPrefix("utun"), isUp, !ip.hasPrefix("127."), !ip.hasPrefix("169.254.") {
                            vpnActive = true
                        }
                    }
                }
            }
            ptr = iface.ifa_next
        }
        return (rx, tx, ipv4, vpnActive)
    }

    /// Reads live Wi-Fi RSSI, PHY standard (Wi-Fi 6), frequency band (5 GHz), and link Mbps via CoreWLAN.
    static func readCoreWLANDetails(existing: WiFiDetails, ipv4: String, vpnActive: Bool, proxy: ProxyInfo?) -> WiFiDetails {
        var d = existing
        if ipv4 != "—" { d.ipv4 = ipv4 }
        d.vpnActive = vpnActive
        if let p = proxy, p.enabled == true {
            d.proxy = [p.type, p.host].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        } else {
            d.proxy = "Direct"
        }

        if let iface = CWWiFiClient.shared().interface() {
            let rssi = iface.rssiValue()
            if rssi < 0 { d.rssi = rssi }
            let rate = iface.transmitRate()
            if rate > 0 { d.txRateMbps = Int(rate.rounded()) }

            switch iface.activePHYMode() {
            case .mode11ax: d.phyMode = "Wi-Fi 6"
            case .mode11ac: d.phyMode = "Wi-Fi 5"
            case .mode11n: d.phyMode = "Wi-Fi 4"
            case .mode11g, .mode11a, .mode11b: d.phyMode = "Wi-Fi"
            default:
                if #available(macOS 15.0, *), iface.activePHYMode().rawValue >= 6 {
                    d.phyMode = "Wi-Fi 7"
                } else {
                    d.phyMode = "Wi-Fi"
                }
            }

            if let ch = iface.wlanChannel() {
                switch ch.channelBand {
                case .band6GHz: d.band = "6 GHz"
                case .band5GHz: d.band = "5 GHz"
                case .band2GHz: d.band = "2.4 GHz"
                default: break
                }
            }
        }
        return d
    }

    /// Fetches Public IP, Location + Country Flag, and ISP asynchronously (cached in AppState).
    static func fetchPublicNetworkInfo() async -> (ip: String, location: String, flag: String, isp: String)? {
        guard let url = URL(string: "https://ipwho.is/") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 4.0)
        req.setValue("MirixCleaner/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["success"] as? Bool) != false else {
            return nil
        }
        let ip = (json["ip"] as? String) ?? "—"
        let region = (json["region"] as? String) ?? ""
        let city = (json["city"] as? String) ?? ""
        let cc = (json["country_code"] as? String) ?? ""
        let loc = [region, city].filter { !$0.isEmpty }.joined(separator: " ")
        let flag = countryCodeToFlag(cc)
        var isp = "—"
        if let conn = json["connection"] as? [String: Any] {
            isp = (conn["isp"] as? String) ?? (conn["org"] as? String) ?? "—"
        }
        return (ip, loc.isEmpty ? "—" : loc, flag, isp)
    }

    private static func countryCodeToFlag(_ code: String) -> String {
        let base: UInt32 = 127397
        var s = ""
        for u in code.uppercased().unicodeScalars where u.value >= 65 && u.value <= 90 {
            if let scalar = UnicodeScalar(base + u.value) {
                s.unicodeScalars.append(scalar)
            }
        }
        return s
    }

    /// Reads real connected accessory batteries (AirPods Case, AirPods, iPhone, Mouse, Keyboard)
    /// directly via IOKit `IOPSCopyPowerSourcesByType(4)` (<0.2ms, zero subprocesses — matches Mole's exact 3 rings!).
    static func readAccessoryBatteries() -> [BatteryAccessory] {
        var found: [BatteryAccessory] = []
        guard let blobRef = _IOPSCopyPowerSourcesByType(4) else { return found }
        let blob = blobRef.takeRetainedValue()
        guard let listRef = IOPSCopyPowerSourcesList(blob) else { return found }
        let list = listRef.takeRetainedValue() as [AnyObject]

        for item in list {
            guard let descRef = IOPSGetPowerSourceDescription(blob, item),
                  let dict = descRef.takeUnretainedValue() as? [String: Any] else { continue }
            let type = (dict["Type"] as? String) ?? ""
            guard type == "Accessory Source" else { continue }
            let name = (dict["Name"] as? String) ?? "Accessory"
            let cat = (dict["Accessory Category"] as? String) ?? ""
            let part = (dict["Part Identifier"] as? String) ?? ""
            let pct = (dict["Current Capacity"] as? Int) ?? 0
            let isCharging = (dict["Is Charging"] as? Bool) ?? false
            let idNum = (dict["Power Source ID"] as? Int) ?? found.count
            let lowName = name.lowercased()
            let lowCat = cat.lowercased()

            let symbol: String
            if lowCat.contains("case") || part.lowercased() == "case" || lowName.contains("case") {
                symbol = "iphone.gen1" // crisp compact vertical case silhouette matching Mole's ring icon
            } else if lowName.contains("airpods") || lowCat.contains("headset") {
                symbol = "airpodspro"
            } else if lowName.contains("iphone") {
                symbol = "iphone"
            } else if lowCat.contains("mouse") || lowName.contains("mouse") {
                symbol = "magicmouse"
            } else if lowCat.contains("keyboard") || lowName.contains("keyboard") {
                symbol = "keyboard"
            } else if lowCat.contains("trackpad") || lowName.contains("trackpad") {
                symbol = "trackpad"
            } else {
                symbol = "headphones"
            }

            found.append(BatteryAccessory(
                id: "iops_\(idNum)_\(part)",
                name: name,
                symbol: symbol,
                percent: pct,
                isCharging: isCharging
            ))
        }

        // Order: Cases/iPhones first, then Headsets/AirPods last (matching Mole: Laptop -> Case -> AirPods!)
        found.sort { a, b in
            let aLast = a.symbol == "airpodspro"
            let bLast = b.symbol == "airpodspro"
            if aLast != bLast { return !aLast }
            return a.id < b.id
        }
        return Array(found.prefix(2))
    }

    /// Reads real connected Bluetooth accessories (fallback to IOKit Accessory Power Sources first).
    static func fetchBluetoothAccessories() async -> [BatteryAccessory] {
        let direct = readAccessoryBatteries()
        if !direct.isEmpty { return direct }
        let res = await ShellRunner.run(
            executable: "/usr/sbin/system_profiler",
            arguments: ["SPBluetoothDataType", "-json"],
            timeoutSeconds: 6
        )
        guard res.exitCode == 0,
              let data = res.stdout.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["SPBluetoothDataType"] as? [[String: Any]] else {
            return []
        }

        var found: [BatteryAccessory] = []
        var seenTypes = Set<String>()

        func parsePercent(_ raw: Any?) -> Int? {
            guard let str = raw as? String else { return nil }
            let digits = str.filter(\.isNumber)
            return Int(digits)
        }

        for section in arr {
            let connectedLists = [
                section["device_connected"] as? [[String: Any]],
                section["device_not_connected"] as? [[String: Any]]
            ]
            for (listIdx, list) in connectedLists.enumerated() {
                guard let devices = list else { continue }
                let isConnectedList = (listIdx == 0)
                for devDict in devices {
                    for (devName, val) in devDict {
                        guard let props = val as? [String: Any] else { continue }
                        let lower = devName.lowercased()
                        let leftPct = parsePercent(props["device_batteryLevelLeft"])
                        let rightPct = parsePercent(props["device_batteryLevelRight"])
                        let casePct = parsePercent(props["device_batteryLevelCase"])
                        let mainPct = parsePercent(props["device_batteryLevelMain"])

                        if lower.contains("airpods"), !seenTypes.contains("airpods") {
                            let best = [leftPct, rightPct, casePct, mainPct].compactMap { $0 }.max()
                            if let pct = best {
                                seenTypes.insert("airpods")
                                found.append(BatteryAccessory(
                                    id: "airpods_\(devName)",
                                    name: devName,
                                    symbol: "airpodspro",
                                    percent: pct,
                                    isCharging: casePct != nil && (leftPct ?? 0) >= 95
                                ))
                            }
                        } else if lower.contains("iphone"), isConnectedList, !seenTypes.contains("iphone") {
                            seenTypes.insert("iphone")
                            found.append(BatteryAccessory(
                                id: "iphone_\(devName)",
                                name: devName,
                                symbol: "iphone",
                                percent: mainPct ?? 80,
                                isCharging: false
                            ))
                        } else if isConnectedList, let pct = mainPct, found.count < 2 {
                            let sym: String
                            if lower.contains("mouse") { sym = "magicmouse" }
                            else if lower.contains("keyboard") { sym = "keyboard" }
                            else if lower.contains("trackpad") { sym = "trackpad" }
                            else if lower.contains("headphone") || lower.contains("beats") { sym = "headphones" }
                            else { continue }
                            found.append(BatteryAccessory(
                                id: "bt_\(devName)",
                                name: devName,
                                symbol: sym,
                                percent: pct,
                                isCharging: false
                            ))
                        }
                    }
                }
            }
        }
        return Array(found.prefix(2))
    }

    /// Builds full Process Detail Inspector snapshot for Mole's row-click / "Why is this running?" modal.
    /// Shares the exact same responsible-PID + `.app` bundle grouping as `fetchRichTopProcesses`.
    static func inspectProcessDetail(for proc: ProcessMetric) async -> ProcessDetailSnapshot {
        let targetPid = proc.pid ?? 0
        let targetName = proc.name ?? "Unknown"

        let appMeta = await captureRunningAppMetadata()
        let runningApps = appMeta.names

        async let psArgsTask = ShellRunner.run(
            executable: "/bin/ps",
            arguments: ["-axo", "pid=,ppid=,user=,etime=,rss=,%cpu=,args="],
            timeoutSeconds: 4
        )
        async let psCommTask = ShellRunner.run(
            executable: "/bin/ps",
            arguments: ["-axo", "pid=,comm="],
            timeoutSeconds: 4
        )
        let psRes = await psArgsTask
        let commRes = await psCommTask

        var commByPid: [Int: String] = [:]
        for line in commRes.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2, let pid = Int(parts[0]), pid > 0 else { continue }
            commByPid[pid] = String(parts[1]).trimmingCharacters(in: .whitespaces)
        }

        struct FullProc {
            let pid: Int
            let ppid: Int
            let user: String
            let etime: String
            let rssBytes: Int64
            let cpu: Double
            let comm: String
            let args: String
            var commName: String {
                if !comm.isEmpty {
                    return (comm as NSString).lastPathComponent
                }
                let firstToken = args.split(separator: " ", maxSplits: 1).first.map(String.init) ?? args
                return (firstToken as NSString).lastPathComponent
            }
        }

        var byPid: [Int: FullProc] = [:]
        var groupingByPid: [Int: ProcessGroupingInfo] = [:]
        var all: [FullProc] = []
        for line in psRes.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 6, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 7,
                  let pid = Int(parts[0]), pid > 0,
                  let ppid = Int(parts[1]),
                  let rssKB = Int64(parts[4]),
                  let cpu = Double(parts[5]) else { continue }
            let args = String(parts[6]).trimmingCharacters(in: .whitespaces)
            let comm = commByPid[pid] ?? (args.split(separator: " ", maxSplits: 1).first.map(String.init) ?? args)
            let fp = FullProc(
                pid: pid,
                ppid: ppid,
                user: String(parts[2]),
                etime: String(parts[3]),
                rssBytes: rssKB * 1024,
                cpu: cpu,
                comm: comm,
                args: args
            )
            byPid[pid] = fp
            groupingByPid[pid] = ProcessGroupingInfo(pid: pid, ppid: ppid, comm: comm)
            all.append(fp)
        }

        func displayNameForPid(_ p: Int) -> String {
            if p == 1 { return "launchd" }
            if let app = runningApps[p] { return app }
            if let fp = byPid[p] {
                if let b = appBundleName(from: fp.comm) { return b }
                return fp.commName
            }
            return "pid \(p)"
        }

        // Build parent breadcrumb chain up to launchd
        var chain: [ProcessBreadcrumb] = []
        var cur = targetPid
        var guardSet = Set<Int>()
        while cur > 0 && !guardSet.contains(cur) && chain.count < 8 {
            guardSet.insert(cur)
            chain.append(ProcessBreadcrumb(name: displayNameForPid(cur), pid: cur))
            if cur == 1 { break }
            cur = byPid[cur]?.ppid ?? 0
        }
        chain.reverse()

        // Find all processes belonging to this exact group using the shared responsible-PID + .app resolver
        let targetKey: String = {
            if targetPid > 0, let fp = byPid[targetPid] {
                return resolveProcessGroup(
                    pid: fp.pid,
                    ppid: fp.ppid,
                    comm: fp.comm,
                    byPid: groupingByPid,
                    appMeta: appMeta
                ).name
            }
            return targetName
        }()
        var groupPids = Set<Int>()
        if targetPid > 0 {
            groupPids.insert(targetPid)
        }
        for fp in all where fp.pid != targetPid {
            let resolved = resolveProcessGroup(
                pid: fp.pid,
                ppid: fp.ppid,
                comm: fp.comm,
                byPid: groupingByPid,
                appMeta: appMeta
            )
            if resolved.name.caseInsensitiveCompare(targetKey) == .orderedSame
                || resolved.name.caseInsensitiveCompare(targetName) == .orderedSame {
                groupPids.insert(fp.pid)
            }
        }

        var totalThreads = 0
        var totalDiskRead: Int64 = 0
        var totalDiskWrite: Int64 = 0
        var totalCPU = 0.0
        var totalMem: Int64 = 0
        var childEntries: [ProcessChildEntry] = []

        for pid in groupPids {
            guard let fp = byPid[pid], let validPid = pid_t(exactly: pid) else { continue }
            let mem = physicalFootprint(pid: validPid) ?? fp.rssBytes
            totalMem += mem
            totalCPU += fp.cpu

            if let rusage = fullRusage(pid: validPid) {
                totalDiskRead += Int64(rusage.ri_diskio_bytesread)
                totalDiskWrite += Int64(rusage.ri_diskio_byteswritten)
            }
            totalThreads += threadCount(pid: validPid)

            let shortName: String = runningApps[pid] ?? fp.commName
            childEntries.append(ProcessChildEntry(name: shortName, pid: pid, cpu: fp.cpu, memoryBytes: mem))
        }

        childEntries.sort { $0.memoryBytes > $1.memoryBytes }
        let visibleChildren = Array(childEntries.prefix(6))
        let extraSlice = childEntries.dropFirst(6)
        let extraCount = extraSlice.count
        let extraMem = extraSlice.reduce(0) { $0 + $1.memoryBytes }

        let primary = byPid[targetPid]
        let validTargetPid = targetPid > 0 ? pid_t(exactly: targetPid) : nil
        let execPath = (validTargetPid.flatMap { executablePath(pid: $0) }) ?? primary?.comm ?? "—"
        let cwdPath = (validTargetPid.flatMap { workingDirectory(pid: $0) }) ?? "—"
        let startedBy = primary.map { displayNameForPid($0.ppid) } ?? "launchd"
        let startedAgo = formatPsEtime(primary?.etime ?? "")

        // Quick lsof check for open files & public listening sockets (scoped to targetPid for <50ms speed)
        var openFilesCount = 0
        var warnings: [String] = []
        if targetPid > 0 {
            let lsofRes = await ShellRunner.run(
                executable: "/usr/sbin/lsof",
                arguments: ["-n", "-P", "-p", "\(targetPid)"],
                timeoutSeconds: 2
            )
            if lsofRes.exitCode == 0 {
                let lines = lsofRes.stdout.components(separatedBy: .newlines).filter { !$0.isEmpty }
                openFilesCount = max(0, lines.count - 1)
                if lines.contains(where: { $0.contains("(LISTEN)") && ($0.contains("*:") || $0.contains("0.0.0.0:")) }) {
                    warnings.append("\(targetName) is listening on a public interface")
                }
            }
        }
        if childEntries.contains(where: { $0.name.lowercased().contains("caffeinate") }) {
            warnings.append("caffeinate is preventing sleep")
        }

        return ProcessDetailSnapshot(
            pid: targetPid,
            name: targetName,
            processCount: max(1, childEntries.count),
            totalCPU: totalCPU > 0 ? totalCPU : (proc.cpu ?? 0),
            totalMemBytes: totalMem > 0 ? totalMem : (proc.memoryBytes ?? 0),
            user: primary?.user ?? NSUserName(),
            startedBy: startedBy,
            parentChain: chain,
            threads: max(1, totalThreads),
            openFiles: openFilesCount,
            startedAgo: startedAgo,
            diskReadBytes: totalDiskRead,
            diskWriteBytes: totalDiskWrite,
            executablePath: execPath,
            commandLine: primary?.args ?? execPath,
            workingDirectory: cwdPath,
            warnings: warnings,
            children: visibleChildren,
            extraCount: extraCount,
            extraMemBytes: extraMem
        )
    }

    static func executablePath(pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let ret = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard ret > 0 else { return nil }
        return String(cString: buf)
    }

    private static func workingDirectory(pid: Int32) -> String? {
        var vpi = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let ret = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vpi, size)
        guard ret == size else { return nil }
        let path = withUnsafePointer(to: &vpi.pvi_cdir.vip_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }
        return path.isEmpty ? nil : path
    }

    private static func threadCount(pid: Int32) -> Int {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.stride)
        let ret = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size)
        guard ret == size else { return 0 }
        return Int(info.pti_threadnum)
    }

    private static func fullRusage(pid: Int32) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
            }
        }
        guard result == 0 else { return nil }
        return info
    }

    private static func formatPsEtime(_ etime: String) -> String {
        let s = etime.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return "—" }
        // ps etime format: [[dd-]hh:]mm:ss
        var days = 0
        var rest = s
        if let dash = s.firstIndex(of: "-") {
            days = Int(s[..<dash]) ?? 0
            rest = String(s[s.index(after: dash)...])
        }
        let comps = rest.split(separator: ":").compactMap { Int($0) }
        let hrs: Int
        let mins: Int
        if comps.count == 3 {
            hrs = comps[0]; mins = comps[1]
        } else if comps.count == 2 {
            hrs = 0; mins = comps[0]
        } else {
            return s
        }
        if days > 0 { return "\(days)d \(hrs)h" }
        if hrs > 0 { return "\(hrs)h \(mins)m" }
        return "\(max(1, mins))m"
    }

    private static func physicalFootprint(pid: Int32) -> Int64? {
        guard let info = fullRusage(pid: pid), info.ri_phys_footprint > 0 else { return nil }
        return Int64(info.ri_phys_footprint)
    }

    /// Reads per-process network traffic snapshot via macOS built-in `nettop -P -L 1 -x -n -J bytes_in,bytes_out`.
    static func fetchNetworkProcesses(
        previousTotals: [String: (bin: Double, bout: Double)],
        dtSeconds: Double
    ) async -> (items: [NetProcessTraffic], totals: [String: (bin: Double, bout: Double)]) {
        let runningApps = await captureRunningAppMetadata().names

        let res = await ShellRunner.run(
            executable: "/usr/bin/nettop",
            arguments: ["-P", "-L", "1", "-x", "-n", "-J", "bytes_in,bytes_out"],
            timeoutSeconds: 3
        )
        guard res.exitCode == 0 else { return ([], previousTotals) }

        var curTotals: [String: (pid: Int, bin: Double, bout: Double)] = [:]
        for line in res.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix(",") else { continue }
            let cols = trimmed.split(separator: ",", omittingEmptySubsequences: false)
            guard cols.count >= 3 else { continue }
            let procCol = String(cols[0]).trimmingCharacters(in: .whitespaces)
            guard let dotIdx = procCol.lastIndex(of: ".") else { continue }
            let rawName = String(procCol[..<dotIdx])
            let pid = Int(procCol[procCol.index(after: dotIdx)...]) ?? 0
            let displayName = runningApps[pid] ?? rawName
            let bin = Double(cols[1].trimmingCharacters(in: .whitespaces)) ?? 0
            let bout = Double(cols[2].trimmingCharacters(in: .whitespaces)) ?? 0
            guard bin > 0 || bout > 0 || runningApps[pid] != nil else { continue }

            if var existing = curTotals[displayName] {
                existing.bin += bin
                existing.bout += bout
                if runningApps[pid] != nil { existing.pid = pid }
                curTotals[displayName] = existing
            } else {
                curTotals[displayName] = (pid, bin, bout)
            }
        }

        let dt = max(dtSeconds, 0.5)
        var items: [NetProcessTraffic] = []
        var nextMap: [String: (bin: Double, bout: Double)] = [:]
        for (name, cur) in curTotals {
            nextMap[name] = (cur.bin, cur.bout)
            let dlKB: Double
            let ulKB: Double
            if let prev = previousTotals[name] {
                dlKB = max(0, cur.bin - prev.bin) / 1000.0 / dt
                ulKB = max(0, cur.bout - prev.bout) / 1000.0 / dt
            } else {
                // First sample before delta exists: show tiny initial order by cumulative bytes
                dlKB = 0
                ulKB = 0
            }
            items.append(NetProcessTraffic(pid: cur.pid, name: name, downloadKBps: dlKB, uploadKBps: ulKB))
        }

        items.sort { a, b in
            let t0 = a.downloadKBps + a.uploadKBps
            let t1 = b.downloadKBps + b.uploadKBps
            if t0 != t1 { return t0 > t1 }
            let c0 = (curTotals[a.name]?.bin ?? 0) + (curTotals[a.name]?.bout ?? 0)
            let c1 = (curTotals[b.name]?.bin ?? 0) + (curTotals[b.name]?.bout ?? 0)
            return c0 > c1
        }
        return (Array(items.prefix(16)), nextMap)
    }

    /// Runs macOS native `networkQuality -c` to measure real Download/Upload Mbps & Responsiveness RPM.
    static func runNetworkSpeedTest() async -> SpeedTestResult? {
        let res = await ShellRunner.run(executable: "/usr/bin/networkQuality", arguments: ["-c"], timeoutSeconds: 30)
        guard res.exitCode == 0,
              let data = res.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let dlBps = (json["dl_throughput"] as? Double) ?? 0
        let ulBps = (json["ul_throughput"] as? Double) ?? 0
        let rpm = (json["responsiveness"] as? Int) ?? Int((json["responsiveness"] as? Double) ?? 0)
        let iface = (json["interface_name"] as? String) ?? "en0"
        return SpeedTestResult(
            downloadMbps: dlBps / 1_000_000.0,
            uploadMbps: ulBps / 1_000_000.0,
            responsivenessRPM: rpm,
            interfaceName: iface
        )
    }

    private static func outerAppBundlePath(from comm: String) -> String? {
        guard let appRange = comm.range(of: ".app/") else { return nil }
        return String(comm[..<appRange.lowerBound]) + ".app"
    }

    private static func appBundleName(from comm: String) -> String? {
        guard let bundlePath = outerAppBundlePath(from: comm) else { return nil }
        let noExt = String(bundlePath.dropLast(4))
        if let slash = noExt.lastIndex(of: "/") {
            return String(noExt[noExt.index(after: slash)...])
        }
        return noExt
    }
}
