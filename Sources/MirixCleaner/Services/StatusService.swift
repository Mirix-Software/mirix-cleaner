import Foundation
import AppKit
import CFNetwork
import CoreAudio
import CoreWLAN
import IOKit
import IOKit.ps
import SystemConfiguration
import Darwin

@_silgen_name("IOPSCopyPowerSourcesByType")
private func _IOPSCopyPowerSourcesByType(_ type: Int32) -> Unmanaged<CFTypeRef>?

struct SmartBatteryTelemetry: Sendable {
    var hasInternalBattery: Bool = false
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
    var permanentFailure: Bool = false
    var currentPercent: Double = 100
    var timeRemainingMinutes: Int = 0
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

    private static func shellSingleQuote(_ value: String) -> String? {
        if value.contains("\n") || value.contains("\r") || value.contains("\0") {
            return nil
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Applies real SMC fan speed mode (`auto`, `cool`, `max`) using macOS native administrator authorization prompt.
    static func applyFanPreset(_ preset: FanPreset) async -> (ok: Bool, message: String) {
        guard let helper = smcHelperPath else {
            return (false, "SMC helper missing")
        }
        guard let quotedHelper = shellSingleQuote(helper) else {
            return (false, "Invalid SMC helper path")
        }
        let mode = preset.rawValue.lowercased()
        let shellCommand = "\(quotedHelper) set \(mode)"
        let script = "do shell script \"\(appleScriptEscape(shellCommand))\" with administrator privileges"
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
    private let collectorQueue = DispatchQueue(label: "com.mirix.status.collector", qos: .utility)
    private let collector = NativeTelemetryCollector()
    private var streamTimer: DispatchSourceTimer?
    private let lock = NSLock()

    deinit {
        stopStreaming()
    }

    func startStreaming(
        intervalSeconds: Int = 2,
        onSnapshot: @escaping @Sendable (StatusSnapshot) -> Void
    ) {
        let clampedInterval = max(1, intervalSeconds)
        let timer = DispatchSource.makeTimerSource(queue: collectorQueue)
        timer.schedule(deadline: .now(), repeating: .seconds(clampedInterval), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let snapshot = self.collector.collectSnapshot()
            onSnapshot(snapshot)
        }

        lock.lock()
        let previous = streamTimer
        streamTimer = timer
        lock.unlock()

        previous?.cancel()
        timer.resume()
    }

    func startLightweightCPUStreaming(
        intervalSeconds: Int = 4,
        onCPUUsage: @escaping @Sendable (Double) -> Void
    ) {
        let clampedInterval = max(1, intervalSeconds)
        let timer = DispatchSource.makeTimerSource(queue: collectorQueue)
        timer.schedule(deadline: .now(), repeating: .seconds(clampedInterval), leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let cpuUsage = self.collector.collectLightweightCPUUsage()
            onCPUUsage(cpuUsage)
        }

        lock.lock()
        let previous = streamTimer
        streamTimer = timer
        lock.unlock()

        previous?.cancel()
        timer.resume()
    }

    func fetchSingleSnapshot() async -> StatusSnapshot? {
        let collector = self.collector
        return await Task.detached(priority: .utility) {
            collector.collectSnapshot()
        }.value
    }

    func fetchHistoryStats() async -> CleanHistoryStats {
        await Task.detached(priority: .utility) {
            var stats = Self.readLocalMoleHistoryLogs()
            let ud = UserDefaults.standard
            let extraCleaned = Int64(ud.integer(forKey: "mirix.extraCleanedBytes"))
            let (updatedTotal, overflow) = stats.totalCleanedBytes.addingReportingOverflow(extraCleaned)
            stats.totalCleanedBytes = overflow
                ? (extraCleaned >= 0 ? Int64.max : Int64.min)
                : updatedTotal
            stats.uninstalledCount += ud.integer(forKey: "mirix.extraUninstalledCount")
            stats.optimizedCount += ud.integer(forKey: "mirix.optimizedCount")
            return stats
        }.value
    }

    func stopStreaming() {
        lock.lock()
        let timer = streamTimer
        streamTimer = nil
        lock.unlock()
        timer?.cancel()
    }

    // MARK: - In-Process Native macOS Telemetry Engine (Zero Subprocesses)

    private struct CoreTicks {
        let user: UInt32
        let system: UInt32
        let idle: UInt32
        let nice: UInt32
    }

    private struct StaticHostProfile: Sendable {
        let host: String
        let platform: String
        let hardware: HardwareInfo
        let coreCount: Int
        let logicalCPU: Int
        let pCoreCount: Int?
        let eCoreCount: Int?
        let gpuName: String
        let gpuCoreCount: Int?
    }

    private final class NativeTelemetryCollector: @unchecked Sendable {
        private static let trashRefreshInterval: TimeInterval = 15.0

        private static let staticProfile: StaticHostProfile = {
            let osv = ProcessInfo.processInfo.operatingSystemVersion
            let verStr = osv.patchVersion > 0
                ? "\(osv.majorVersion).\(osv.minorVersion).\(osv.patchVersion)"
                : "\(osv.majorVersion).\(osv.minorVersion)"

            var memBytes: UInt64 = 0
            var memLen = MemoryLayout<UInt64>.size
            sysctlbyname("hw.memsize", &memBytes, &memLen, nil, 0)
            let ramGB = Int((Double(memBytes) / 1_073_741_824.0).rounded())
            let totalRAM = ramGB > 0 ? "\(ramGB) GB" : "—"

            let diskCap = StatusService.readRootDiskCapacity()
            let diskGB = Int((Double(diskCap.total) / 1_000_000_000.0).rounded())
            let diskSize = diskGB > 0 ? "\(diskGB) GB" : "—"

            let model = StatusService.sysctlString("hw.model")
            let cpuBrand = StatusService.sysctlString("machdep.cpu.brand_string")
            let cpuModel = cpuBrand.isEmpty ? "Apple Silicon" : cpuBrand

            let coreCount = StatusService.sysctlInt("hw.physicalcpu")
                ?? ProcessInfo.processInfo.activeProcessorCount
            let logicalCPU = StatusService.sysctlInt("hw.logicalcpu") ?? coreCount
            let pCoreCount = StatusService.sysctlInt("hw.perflevel0.physicalcpu")
            let eCoreCount = StatusService.sysctlInt("hw.perflevel1.physicalcpu")

            let gpuHW = StatusService.readGPUHardwareInfo()
            let gpuName = gpuHW.name.isEmpty ? cpuModel : gpuHW.name

            return StaticHostProfile(
                // ProcessInfo.hostName looks the name up on the network, and macOS asks about local devices because of it
                host: StatusService.sysctlString("kern.hostname"),
                platform: "darwin \(verStr)",
                hardware: HardwareInfo(
                    model: model.isEmpty ? "Mac" : model,
                    cpuModel: cpuModel,
                    totalRAM: totalRAM,
                    diskSize: diskSize,
                    osVersion: "macOS \(verStr)",
                    refreshRate: nil
                ),
                coreCount: coreCount,
                logicalCPU: logicalCPU,
                pCoreCount: pCoreCount,
                eCoreCount: eCoreCount,
                gpuName: gpuName,
                gpuCoreCount: gpuHW.coreCount
            )
        }()

        private let stateLock = NSLock()
        private let isoFormatter = ISO8601DateFormatter()
        private var prevCPUTicks: [CoreTicks]?
        private var prevDiskReadBytes: UInt64 = 0
        private var prevDiskWriteBytes: UInt64 = 0
        private var prevDiskSampleTime: TimeInterval = 0
        private var prevNetRxBytes: UInt64 = 0
        private var prevNetTxBytes: UInt64 = 0
        private var prevNetSampleTime: TimeInterval = 0
        private var cachedTrashSize: Int64 = 0
        private var lastTrashCheckTime: TimeInterval = 0

        func collectLightweightCPUUsage() -> Double {
            let current = StatusService.readCPUTicks()
            guard !current.isEmpty else { return 0 }

            stateLock.lock()
            let prior = prevCPUTicks
            prevCPUTicks = current
            stateLock.unlock()

            guard let prior, prior.count == current.count else {
                return 0
            }
            return StatusService.computeCPUUsage(prev: prior, cur: current).overall
        }

        func collectSnapshot() -> StatusSnapshot {
            let profile = Self.staticProfile
            let nowMono = ProcessInfo.processInfo.systemUptime

            // CPU per-core delta via Mach host_processor_info (E-cores first on Apple Silicon)
            stateLock.lock()
            let priorTicks = prevCPUTicks
            let shouldRefreshTrash = lastTrashCheckTime == 0 || (nowMono - lastTrashCheckTime) >= Self.trashRefreshInterval
            let prevTrash = cachedTrashSize
            stateLock.unlock()

            let firstCPUSample = StatusService.readCPUTicks()
            let prevForDelta: [CoreTicks]
            let curForDelta: [CoreTicks]
            if let prior = priorTicks, prior.count == firstCPUSample.count, !firstCPUSample.isEmpty {
                prevForDelta = prior
                curForDelta = firstCPUSample
            } else if !firstCPUSample.isEmpty {
                // First sample before a prior delta exists: take a brief follow-up sample for real initial bars
                Thread.sleep(forTimeInterval: 0.08)
                prevForDelta = firstCPUSample
                curForDelta = StatusService.readCPUTicks()
            } else {
                prevForDelta = []
                curForDelta = []
            }

            let cpuDelta = StatusService.computeCPUUsage(prev: prevForDelta, cur: curForDelta)
            var loads = [Double](repeating: 0, count: 3)
            let loadCount = getloadavg(&loads, 3)

            let cpuInfo = CPUInfo(
                usage: cpuDelta.overall,
                perCore: cpuDelta.perCore,
                load1: loadCount >= 1 ? loads[0] : 0,
                load5: loadCount >= 2 ? loads[1] : 0,
                load15: loadCount >= 3 ? loads[2] : 0,
                coreCount: profile.coreCount,
                logicalCPU: profile.logicalCPU,
                pCoreCount: profile.pCoreCount,
                eCoreCount: profile.eCoreCount
            )

            // Trash size throttled to at most once every 15s so regular ticks stay <1 ms
            let trashSize: Int64
            if shouldRefreshTrash {
                trashSize = FastDiskScanner.directorySizeSingleThread(atPath: "\(NSHomeDirectory())/.Trash")
            } else {
                trashSize = prevTrash
            }

            let gpuUsage = StatusService.readLiveGPUUtilization() ?? 0
            let gpuInfo = GPUInfo(
                name: profile.gpuName,
                usage: gpuUsage,
                memoryUsed: nil,
                memoryTotal: nil,
                coreCount: profile.gpuCoreCount,
                note: nil
            )

            let mem = StatusService.readMemoryBreakdown()
            let swap = StatusService.readSwapUsage()
            let memoryInfo = MemoryInfo(
                used: mem.usedBytes,
                total: mem.totalBytes,
                available: max(0, mem.totalBytes - mem.usedBytes),
                usedPercent: mem.usedPercent,
                swapUsed: swap.used,
                swapTotal: swap.total,
                cached: nil,
                pressure: mem.pressureLabel
            )

            let diskCap = StatusService.readRootDiskCapacity()
            let diskUsed = max(0, diskCap.total - diskCap.available)
            let diskUsedPercent = diskCap.total > 0
                ? min(100.0, max(0.0, Double(diskUsed) / Double(diskCap.total) * 100.0))
                : 0.0
            let diskInfo = DiskInfo(
                mount: "/",
                device: nil,
                used: diskUsed,
                total: diskCap.total,
                usedPercent: diskUsedPercent,
                fstype: "apfs",
                external: false,
                smartStatus: nil,
                purgeable: nil
            )

            let diskTotals = StatusService.readDiskIOTotals()
            let net = StatusService.readLiveNetworkSnapshot()
            let proxy = StatusService.readSystemProxy()
            let smart = StatusService.readSmartBatteryTelemetry()
            let smc = NativeSMCReader.shared.readSnapshot()
            let uptimeSeconds = StatusService.readUptimeSeconds()
            let uptimeStr = StatusService.formatUptimeCompact(uptimeSeconds)
            let procCount = max(0, Int(proc_listallpids(nil, 0)))

            // Commit rolling counters and format timestamp under lock
            let collectedAt: String
            let diskReadRate: Double
            let diskWriteRate: Double
            let netRxRate: Double
            let netTxRate: Double

            let sampleTime = ProcessInfo.processInfo.systemUptime

            stateLock.lock()
            if !curForDelta.isEmpty {
                prevCPUTicks = curForDelta
            }
            if shouldRefreshTrash {
                cachedTrashSize = trashSize
                lastTrashCheckTime = sampleTime
            }

            if prevDiskSampleTime > 0 && sampleTime > prevDiskSampleTime {
                let dt = sampleTime - prevDiskSampleTime
                let dRead = diskTotals.readBytes >= prevDiskReadBytes ? Double(diskTotals.readBytes - prevDiskReadBytes) : 0
                let dWrite = diskTotals.writeBytes >= prevDiskWriteBytes ? Double(diskTotals.writeBytes - prevDiskWriteBytes) : 0
                diskReadRate = dRead / dt / 1_000_000.0
                diskWriteRate = dWrite / dt / 1_000_000.0
            } else {
                diskReadRate = 0
                diskWriteRate = 0
            }
            if sampleTime >= prevDiskSampleTime {
                prevDiskReadBytes = diskTotals.readBytes
                prevDiskWriteBytes = diskTotals.writeBytes
                prevDiskSampleTime = sampleTime
            }

            if prevNetSampleTime > 0 && sampleTime > prevNetSampleTime {
                let dt = sampleTime - prevNetSampleTime
                let dRx = net.rxBytes >= prevNetRxBytes ? Double(net.rxBytes - prevNetRxBytes) : 0
                let dTx = net.txBytes >= prevNetTxBytes ? Double(net.txBytes - prevNetTxBytes) : 0
                netRxRate = dRx / dt / 1_000_000.0
                netTxRate = dTx / dt / 1_000_000.0
            } else {
                netRxRate = 0
                netTxRate = 0
            }
            if sampleTime >= prevNetSampleTime {
                prevNetRxBytes = net.rxBytes
                prevNetTxBytes = net.txBytes
                prevNetSampleTime = sampleTime
            }

            collectedAt = isoFormatter.string(from: Date())
            stateLock.unlock()

            let batteries: [BatteryInfo]
            if smart.hasInternalBattery {
                let status: String
                if smart.isCharging {
                    status = "Charging"
                } else if smart.externalConnected {
                    status = (smart.fullyCharged || smart.currentPercent >= 99.5) ? "Charged" : "Not Charging"
                } else {
                    status = "Discharging"
                }
                let timeLeft: String? = {
                    guard smart.timeRemainingMinutes > 0 else { return nil }
                    let h = smart.timeRemainingMinutes / 60
                    let m = smart.timeRemainingMinutes % 60
                    return h > 0 ? (m > 0 ? "\(h)h \(m)m" : "\(h)h") : "\(m)m"
                }()
                let capacity: Int? = smart.designCapacityMAh > 0
                    ? Int((Double(smart.fullChargeCapacityMAh) / Double(smart.designCapacityMAh) * 100.0).rounded())
                    : nil
                let health: String?
                if smart.permanentFailure {
                    health = "Service Recommended"
                } else if let cap = capacity {
                    if cap < 60 {
                        health = "Service Recommended"
                    } else if cap < 80 {
                        health = "Fair"
                    } else {
                        health = "Good"
                    }
                } else {
                    health = nil
                }
                batteries = [BatteryInfo(
                    percent: smart.currentPercent,
                    status: status,
                    timeLeft: timeLeft,
                    health: health,
                    cycleCount: smart.cycleCount,
                    capacity: capacity
                )]
            } else {
                batteries = []
            }

            let cpuTemp = (smc?.cpuTemp ?? 0) > 0 ? smc?.cpuTemp : nil
            let gpuTemp = (smc?.gpuTemp ?? 0) > 0 ? smc?.gpuTemp : nil
            let sysPower: Double? = (smc?.systemPower ?? 0) > 0
                ? smc?.systemPower
                : (smart.systemPowerW > 0 ? smart.systemPowerW : nil)
            let thermalInfo = ThermalInfo(
                cpuTemp: cpuTemp,
                gpuTemp: gpuTemp,
                batteryTemp: smart.temperatureC > 0 ? smart.temperatureC : nil,
                fanSpeed: smc?.averageRPM,
                fanCount: smc?.fanCount,
                systemPower: sysPower,
                adapterPower: smart.externalConnected && smart.inputPowerW > 0 ? smart.inputPowerW : nil,
                batteryPower: smart.hasInternalBattery ? smart.batteryPowerW : nil
            )

            let health = StatusService.computeHealthScore(
                cpuUsage: cpuDelta.overall,
                memUsedPercent: mem.usedPercent,
                memPressure: mem.pressureLabel,
                diskUsedPercent: diskUsedPercent,
                diskUsedBytes: diskUsed,
                diskTotalBytes: diskCap.total,
                cpuTemp: cpuTemp ?? 0,
                diskReadMBs: diskReadRate,
                diskWriteMBs: diskWriteRate,
                batteries: batteries,
                uptimeSeconds: uptimeSeconds
            )

            return StatusSnapshot(
                collectedAt: collectedAt,
                host: profile.host,
                platform: profile.platform,
                uptime: uptimeStr,
                uptimeSeconds: uptimeSeconds,
                procs: procCount,
                hardware: profile.hardware,
                healthScore: health.score,
                healthScoreMsg: health.message,
                cpu: cpuInfo,
                gpu: [gpuInfo],
                memory: memoryInfo,
                disks: [diskInfo],
                trashSize: trashSize,
                diskIO: DiskIOInfo(readRate: diskReadRate, writeRate: diskWriteRate),
                network: [NetworkInfo(
                    name: net.primaryInterface,
                    rxRateMBs: netRxRate,
                    txRateMBs: netTxRate,
                    ip: net.ipv4 != "—" ? net.ipv4 : nil
                )],
                networkHistory: nil,
                proxy: proxy,
                batteries: batteries,
                thermal: thermalInfo,
                bluetooth: nil,
                topProcesses: nil
            )
        }
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, value > 0 else { return nil }
        return Int(value)
    }

    private static func readUptimeSeconds() -> Int64 {
        var boottime = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boottime, &size, nil, 0) == 0, boottime.tv_sec > 0 else {
            return 0
        }
        return max(0, Int64(time(nil)) - Int64(boottime.tv_sec))
    }

    private static func formatUptimeCompact(_ seconds: Int64) -> String {
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let mins = (seconds % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }

    private static func readCPUTicks() -> [CoreTicks] {
        let host = mach_host_self()
        defer {
            if host != MACH_PORT_NULL {
                mach_port_deallocate(mach_task_self_, host)
            }
        }
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        let kr = host_processor_info(
            host,
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )
        guard kr == KERN_SUCCESS, let info = cpuInfo else { return [] }
        defer {
            let byteSize = vm_size_t(Int(numCPUInfo) * MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), byteSize)
        }

        let stateCount = Int(CPU_STATE_MAX)
        let cpuCount = Int(numCPUs)
        guard Int(numCPUInfo) >= cpuCount * stateCount else { return [] }

        var ticks: [CoreTicks] = []
        ticks.reserveCapacity(cpuCount)
        for i in 0..<cpuCount {
            let base = i * stateCount
            ticks.append(CoreTicks(
                user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            ))
        }
        return ticks
    }

    private static func computeCPUUsage(prev: [CoreTicks], cur: [CoreTicks]) -> (overall: Double, perCore: [Double]) {
        guard !prev.isEmpty, prev.count == cur.count else { return (0, []) }
        var perCore: [Double] = []
        perCore.reserveCapacity(cur.count)
        var sumBusy = 0.0
        var sumTotal = 0.0

        for i in 0..<cur.count {
            let du = Double(cur[i].user &- prev[i].user)
            let ds = Double(cur[i].system &- prev[i].system)
            let di = Double(cur[i].idle &- prev[i].idle)
            let dn = Double(cur[i].nice &- prev[i].nice)
            let busy = du + ds + dn
            let total = busy + di
            let pct = total > 0 ? min(100.0, max(0.0, busy / total * 100.0)) : 0.0
            perCore.append(pct)
            sumBusy += busy
            sumTotal += total
        }

        let overall = sumTotal > 0 ? min(100.0, max(0.0, sumBusy / sumTotal * 100.0)) : 0.0
        return (overall, perCore)
    }

    private static func readGPUHardwareInfo() -> (name: String, coreCount: Int?) {
        var name = ""
        var coreCount: Int?
        for className in ["AGXAccelerator", "IOAccelerator"] {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iterator) }
            while true {
                let service = IOIteratorNext(iterator)
                guard service != 0 else { break }
                defer { IOObjectRelease(service) }
                var propsRef: Unmanaged<CFMutableDictionary>?
                guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                      let dict = propsRef?.takeRetainedValue() as? [String: Any] else {
                    continue
                }
                if coreCount == nil, let num = dict["gpu-core-count"] as? NSNumber, num.intValue > 0 {
                    coreCount = num.intValue
                }
                if name.isEmpty {
                    if let str = dict["model"] as? String, !str.isEmpty {
                        name = str
                    } else if let data = dict["model"] as? Data {
                        let decoded = String(decoding: data.prefix(while: { $0 != 0 }), as: UTF8.self)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !decoded.isEmpty {
                            name = decoded
                        }
                    }
                }
                if coreCount != nil && !name.isEmpty {
                    return (name, coreCount)
                }
            }
        }
        return (name, coreCount)
    }

    private static func readSwapUsage() -> (used: Int64, total: Int64) {
        var xsw = xsw_usage()
        var len = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &xsw, &len, nil, 0) == 0 else { return (0, 0) }
        return (Int64(xsw.xsu_used), Int64(xsw.xsu_total))
    }

    private static let rootDiskCapacityCacheInterval: TimeInterval = 15.0
    private final class RootDiskCapacityCache: @unchecked Sendable {
        let lock = NSLock()
        var lastRefreshTime: TimeInterval = 0
        var cachedPurgeableDelta: Int64 = 0
    }
    private static let rootDiskCapacityCache = RootDiskCapacityCache()

    private static func readRootDiskCapacity() -> (total: Int64, available: Int64) {
        var fs = statfs()
        let hasStatFS = statfs("/", &fs) == 0
        let statfsTotal: Int64
        let statfsAvailable: Int64
        if hasStatFS {
            let blockSize = UInt64(max(0, Int64(fs.f_bsize)))
            let (rawTotal, totOverflow) = fs.f_blocks.multipliedReportingOverflow(by: blockSize)
            let (rawAvail, availOverflow) = fs.f_bavail.multipliedReportingOverflow(by: blockSize)
            statfsTotal = totOverflow ? Int64.max : Int64(clamping: rawTotal)
            statfsAvailable = availOverflow ? Int64.max : Int64(clamping: rawAvail)
        } else {
            statfsTotal = 0
            statfsAvailable = 0
        }

        let nowMono = ProcessInfo.processInfo.systemUptime
        let cache = rootDiskCapacityCache
        cache.lock.lock()
        let shouldRefresh = cache.lastRefreshTime == 0 || (nowMono - cache.lastRefreshTime) >= rootDiskCapacityCacheInterval
        let cachedDelta = cache.cachedPurgeableDelta
        cache.lock.unlock()

        if !shouldRefresh && hasStatFS {
            let (combined, overflow) = statfsAvailable.addingReportingOverflow(cachedDelta)
            let available = min(statfsTotal, overflow ? Int64.max : max(0, combined))
            return (statfsTotal, available)
        }

        let url = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            if hasStatFS {
                cache.lock.lock()
                cache.lastRefreshTime = nowMono
                cache.lock.unlock()
                let (combined, overflow) = statfsAvailable.addingReportingOverflow(cachedDelta)
                let available = min(statfsTotal, overflow ? Int64.max : max(0, combined))
                return (statfsTotal, available)
            }
            return (statfsTotal, statfsAvailable)
        }
        let total = values.volumeTotalCapacity.map { Int64($0) } ?? statfsTotal
        let basic = values.volumeAvailableCapacity.map { Int64($0) } ?? statfsAvailable
        let available: Int64
        let delta: Int64
        if let important = values.volumeAvailableCapacityForImportantUsage, important >= 0 {
            available = important
            delta = max(0, important - basic)
        } else {
            available = basic
            delta = 0
        }

        cache.lock.lock()
        cache.cachedPurgeableDelta = delta
        cache.lastRefreshTime = nowMono
        cache.lock.unlock()

        return (total, available)
    }

    private static func readDiskIOTotals() -> (readBytes: UInt64, writeBytes: UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
            return (0, 0)
        }
        defer { IOObjectRelease(iterator) }

        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            var propsRef: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = propsRef?.takeRetainedValue() as? [String: Any],
                  let stats = dict["Statistics"] as? [String: Any] else {
                continue
            }
            if let r = stats["Bytes (Read)"] as? NSNumber {
                totalRead &+= r.uint64Value
            }
            if let w = stats["Bytes (Write)"] as? NSNumber {
                totalWrite &+= w.uint64Value
            }
        }
        return (totalRead, totalWrite)
    }

    private static func readSystemProxy() -> ProxyInfo {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else {
            return ProxyInfo(enabled: false, type: nil, host: nil)
        }
        let checks: [(enableKey: String, hostKey: String, portKey: String, type: String)] = [
            ("HTTPEnable", "HTTPProxy", "HTTPPort", "HTTP"),
            ("HTTPSEnable", "HTTPSProxy", "HTTPSPort", "HTTPS"),
            ("SOCKSEnable", "SOCKSProxy", "SOCKSPort", "SOCKS")
        ]
        for check in checks {
            let enabled = ((settings[check.enableKey] as? NSNumber)?.intValue ?? 0) != 0
            if enabled, let rawHost = settings[check.hostKey] as? String, !rawHost.isEmpty {
                let port = (settings[check.portKey] as? NSNumber)?.intValue ?? 0
                let host = port > 0 ? "\(rawHost):\(port)" : rawHost
                return ProxyInfo(enabled: true, type: check.type, host: host)
            }
        }
        return ProxyInfo(enabled: false, type: nil, host: nil)
    }

    private static func computeHealthScore(
        cpuUsage: Double,
        memUsedPercent: Double,
        memPressure: String,
        diskUsedPercent: Double,
        diskUsedBytes: Int64,
        diskTotalBytes: Int64,
        cpuTemp: Double,
        diskReadMBs: Double,
        diskWriteMBs: Double,
        batteries: [BatteryInfo],
        uptimeSeconds: Int64
    ) -> (score: Int, message: String) {
        var score = 100.0
        var issues: [String] = []

        // 1. CPU (max 30 pts)
        if cpuUsage > 50.0 {
            if cpuUsage > 85.0 {
                score -= (cpuUsage - 50.0) * 30.0 / 50.0
                issues.append("High CPU")
            } else {
                score -= (cpuUsage - 50.0) * 15.0 / 35.0
            }
        }

        // 2. Memory usage (max 25 pts) + pressure (5 / 15 pts)
        if memUsedPercent > 70.0 {
            if memUsedPercent > 88.0 {
                score -= (memUsedPercent - 70.0) * 25.0 / 30.0
                issues.append("High Memory")
            } else {
                score -= (memUsedPercent - 70.0) * 12.5 / 18.0
            }
        }
        let pressure = memPressure.lowercased()
        if pressure == "warn" {
            score -= 5.0
            issues.append("Memory Pressure")
        } else if pressure == "critical" {
            score -= 15.0
            issues.append("Critical Memory")
        }

        // 3. Primary disk (max 20 pts) + critical free space (< 30 GB decimal)
        if diskUsedPercent > 80.0 {
            if diskUsedPercent > 93.0 {
                score -= (diskUsedPercent - 80.0)
            } else {
                score -= (diskUsedPercent - 80.0) * 10.0 / 13.0
            }
        }
        let freeBytes = max(0, diskTotalBytes - diskUsedBytes)
        if diskUsedPercent >= 90.0 && freeBytes < 30_000_000_000 {
            issues.append("Disk Almost Full")
        }

        // 4. Thermal (max 15 pts)
        if cpuTemp > 0.0 {
            if cpuTemp > 85.0 {
                score -= 15.0
                issues.append("Overheating")
            } else if cpuTemp > 65.0 {
                score -= (cpuTemp - 65.0) * 15.0 / 20.0
            }
        }

        // 5. Disk I/O (max 10 pts)
        let totalIO = diskReadMBs + diskWriteMBs
        if totalIO > 150.0 {
            score -= 10.0
            issues.append("Heavy Disk IO")
        } else if totalIO > 50.0 {
            score -= (totalIO - 50.0) * 10.0 / 100.0
        }

        // 6. Battery health (worst across batteries: danger -5, warn -2)
        let serviceStrings: Set<String> = [
            "replace now", "replace soon", "check battery",
            "service battery", "service recommended", "permanent battery failure"
        ]
        var worstBattery = "ok"
        for b in batteries {
            let h = (b.health ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cap = b.capacity ?? 100
            let cycles = b.cycleCount ?? 0
            let state: String
            if serviceStrings.contains(h) || (cap > 0 && cap < 60) {
                state = "danger"
            } else if cycles > 1000 || (cap > 0 && cap < 80) {
                state = "warn"
            } else {
                state = "ok"
            }
            if state == "danger" {
                worstBattery = "danger"
                break
            }
            if state == "warn" {
                worstBattery = "warn"
            }
        }
        if worstBattery == "danger" {
            score -= 5.0
            issues.append("Battery Service Soon")
        } else if worstBattery == "warn" {
            score -= 2.0
        }

        // 7. Uptime (> 14d: -3 + advisory, > 7d: -1)
        if uptimeSeconds > 1_209_600 {
            score -= 3.0
            issues.append("Restart Recommended")
        } else if uptimeSeconds > 604_800 {
            score -= 1.0
        }

        score = max(0.0, min(100.0, score))
        let base: String
        if score >= 85.0 {
            base = "Excellent"
        } else if score >= 65.0 {
            base = "Good"
        } else if score >= 45.0 {
            base = "Fair"
        } else {
            base = "Needs Attention"
        }
        let message = issues.isEmpty ? base : "\(base): \(issues.joined(separator: ", "))"
        return (Int(score), message)
    }

    private static let maxHistoryLogBytes: Int64 = 16 * 1024 * 1024

    private static func readBoundedRegularUTF8File(atPath path: String, maxBytes: Int64 = maxHistoryLogBytes) -> String? {
        guard maxBytes > 0 else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size > 0,
              st.st_size <= maxBytes else {
            close(fd)
            return nil
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard let count = Int(exactly: maxBytes),
              let data = try? handle.read(upToCount: count),
              !data.isEmpty else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func readLocalMoleHistoryLogs() -> CleanHistoryStats {
        let home = NSHomeDirectory()
        var deletionsBytes: Int64 = 0
        var uninstalledCount = 0

        for delPath in [
            "\(home)/Library/Logs/mole/deletions.log.old",
            "\(home)/Library/Logs/mole/deletions.log"
        ] {
            guard let text = readBoundedRegularUTF8File(atPath: delPath) else { continue }
            for line in text.split(whereSeparator: \.isNewline) {
                let cols = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
                guard cols.count >= 5 else { continue }
                let status = cols[3].trimmingCharacters(in: .whitespaces)
                guard status == "ok" else { continue }
                if let kb = Int64(cols[2].trimmingCharacters(in: .whitespaces)),
                   kb > 0, kb <= Int64.max / 1024 {
                    let (sum, overflow) = deletionsBytes.addingReportingOverflow(kb * 1024)
                    deletionsBytes = overflow ? Int64.max : sum
                }
                let path = cols[4].trimmingCharacters(in: .whitespaces)
                if path.hasSuffix(".app") {
                    uninstalledCount += 1
                }
            }
        }

        let primaryTexts = [
            "\(home)/Library/Logs/mole/operations.log.old",
            "\(home)/Library/Logs/mole/operations.log"
        ].compactMap { readBoundedRegularUTF8File(atPath: $0) }
        let opsTexts = primaryTexts.isEmpty
            ? [readBoundedRegularUTF8File(atPath: "\(home)/.config/mole/operations.log")].compactMap { $0 }
            : primaryTexts

        var opsCleanedBytes: Int64 = 0
        for text in opsTexts {
            for line in text.split(whereSeparator: \.isNewline) {
                guard line.hasPrefix("# ========== "), line.contains(" session ended at ") else { continue }
                if line.contains("-dry-run") { continue }
                guard line.hasPrefix("# ========== clean ") || line.hasPrefix("# ========== uninstall ") else { continue }
                let stripped = line.replacingOccurrences(of: " ==========", with: "")
                if let lastComma = stripped.lastIndex(of: ",") {
                    let sizeToken = stripped[stripped.index(after: lastComma)...].trimmingCharacters(in: .whitespaces)
                    let (sum, overflow) = opsCleanedBytes.addingReportingOverflow(parseCompactSizeBytes(sizeToken))
                    opsCleanedBytes = overflow ? Int64.max : sum
                }
            }
        }

        return CleanHistoryStats(
            totalCleanedBytes: max(deletionsBytes, opsCleanedBytes),
            uninstalledCount: uninstalledCount,
            optimizedCount: 0
        )
    }

    private static func parseCompactSizeBytes(_ token: String) -> Int64 {
        let s = token.trimmingCharacters(in: .whitespaces).uppercased()
        guard !s.isEmpty else { return 0 }
        let multipliers: [(suffix: String, factor: Double)] = [
            ("TB", 1_099_511_627_776.0),
            ("GB", 1_073_741_824.0),
            ("MB", 1_048_576.0),
            ("KB", 1_024.0),
            ("B", 1.0)
        ]
        for m in multipliers where s.hasSuffix(m.suffix) {
            let numStr = s.dropLast(m.suffix.count).trimmingCharacters(in: .whitespaces)
            guard let val = Double(numStr), val.isFinite, val > 0 else { return 0 }
            let product = val * m.factor
            guard product.isFinite, product < Double(Int64.max / 2) else { return 0 }
            return Int64(product.rounded())
        }
        return 0
    }

    @MainActor
    static let systemDaemonGearIcon: NSImage = {
        let settingsPath = "/System/Applications/System Settings.app"
        if FileManager.default.fileExists(atPath: settingsPath) {
            return NSWorkspace.shared.icon(forFile: settingsPath)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }()

    private static let smallIconCacheLock = NSLock()
    private static var smallIconCGImageCache: [String: CGImage] = [:]
    private static var smallIconDaemonNames: Set<String> = []
    private static let smallIconCacheLimit = 256
    static let processRowIconPointSize: CGFloat = 19

    /// Pre-rasterizes an NSImage into a 38x38 px (@2x) CGImage so scrolling never resamples
    /// 1024x1024 multi-representation workspace icons on every frame.
    private static func rasterizedSmallCGImage(_ source: NSImage, pointSize: CGFloat = processRowIconPointSize, scale: CGFloat = 2) -> CGImage? {
        let pixels = max(1, Int((pointSize * scale).rounded()))
        var proposedRect = NSRect(x: 0, y: 0, width: pointSize, height: pointSize)
        guard let cgImage = source.cgImage(forProposedRect: &proposedRect, context: nil, hints: [
            .ctm: AffineTransform(scale: scale)
        ]) ?? source.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil),
              let ctx = CGContext(
                data: nil,
                width: pixels,
                height: pixels,
                bitsPerComponent: 8,
                bytesPerRow: pixels * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        return ctx.makeImage()
    }

    private static let smallDaemonGearCGImage: CGImage? = {
        let settingsPath = "/System/Applications/System Settings.app"
        let raw: NSImage
        if FileManager.default.fileExists(atPath: settingsPath) {
            raw = NSWorkspace.shared.icon(forFile: settingsPath)
        } else {
            raw = NSWorkspace.shared.icon(for: .applicationBundle)
        }
        return rasterizedSmallCGImage(raw)
    }()

    private static func cachedSmallCGImage(forKey key: String) -> CGImage? {
        smallIconCacheLock.lock()
        defer { smallIconCacheLock.unlock() }
        return smallIconCGImageCache[key]
    }

    private static func storeSmallCGImage(_ cg: CGImage, forKey key: String) {
        smallIconCacheLock.lock()
        defer { smallIconCacheLock.unlock() }
        if smallIconCGImageCache.count >= smallIconCacheLimit {
            smallIconCGImageCache.removeAll(keepingCapacity: true)
        }
        smallIconCGImageCache[key] = cg
    }

    private static func cachedFileIconCGImage(atPath path: String) -> CGImage? {
        let key = "file:\(path)"
        if let hit = cachedSmallCGImage(forKey: key) { return hit }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let cg = rasterizedSmallCGImage(NSWorkspace.shared.icon(forFile: path)) else { return nil }
        storeSmallCGImage(cg, forKey: key)
        return cg
    }

    /// Thread-safe, cache-backed 19x19pt (@2x) CGImage lookup for a process row.
    /// Avoids repeated disk stats and large icon decoding during scrolling.
    static func smallIconCGImageForProcess(pid: Int, name: String) -> CGImage? {
        if pid > 0, let validPid = pid_t(exactly: pid) {
            if let running = NSRunningApplication(processIdentifier: validPid) {
                if running.activationPolicy != .regular {
                    let candidatePath = running.bundleURL?.path ?? executablePath(pid: validPid)
                    if let candidatePath,
                       let bundlePath = outerAppBundlePath(from: candidatePath),
                       let cg = cachedFileIconCGImage(atPath: bundlePath) {
                        return cg
                    }
                }
                let appKey = "app:\(running.bundleIdentifier ?? name)"
                if let hit = cachedSmallCGImage(forKey: appKey) { return hit }
                if let icon = running.icon, let cg = rasterizedSmallCGImage(icon) {
                    storeSmallCGImage(cg, forKey: appKey)
                    return cg
                }
            } else if let execPath = executablePath(pid: validPid),
                      let bundlePath = outerAppBundlePath(from: execPath),
                      let cg = cachedFileIconCGImage(atPath: bundlePath) {
                return cg
            }
        }
        let low = name.lowercased()
        if low == "finder", let cg = cachedFileIconCGImage(atPath: "/System/Library/CoreServices/Finder.app") {
            return cg
        }
        if (low.hasPrefix("mds") || low == "spotlight"),
           let cg = cachedFileIconCGImage(atPath: "/System/Library/CoreServices/Spotlight.app") {
            return cg
        }
        if low == "systemuiserver" {
            let key = "ut:appbundle"
            if let hit = cachedSmallCGImage(forKey: key) { return hit }
            if let cg = rasterizedSmallCGImage(NSWorkspace.shared.icon(for: .applicationBundle)) {
                storeSmallCGImage(cg, forKey: key)
                return cg
            }
        }
        let nameKey = "name:\(low)"
        if let hit = cachedSmallCGImage(forKey: nameKey) { return hit }
        smallIconCacheLock.lock()
        let isKnownDaemon = smallIconDaemonNames.contains(low)
        smallIconCacheLock.unlock()
        if !isKnownDaemon {
            let candidates = [
                "/Applications/\(name).app",
                "/System/Applications/\(name).app",
                "/System/Library/CoreServices/\(name).app"
            ]
            for c in candidates {
                if let cg = cachedFileIconCGImage(atPath: c) {
                    storeSmallCGImage(cg, forKey: nameKey)
                    return cg
                }
            }
            smallIconCacheLock.lock()
            if smallIconDaemonNames.count >= smallIconCacheLimit * 2 {
                smallIconDaemonNames.removeAll(keepingCapacity: true)
            }
            smallIconDaemonNames.insert(low)
            smallIconCacheLock.unlock()
        }
        return smallDaemonGearCGImage
    }

    /// Pre-warms 19x19pt (@2x) CGImage icons for all processes off the main actor.
    static func prewarmSmallProcessIcons(for processes: [ProcessMetric]) -> [String: CGImage] {
        var result: [String: CGImage] = [:]
        result.reserveCapacity(processes.count)
        for p in processes {
            let pid = p.pid ?? 0
            let name = p.name ?? ""
            let key = "\(pid)|\(name)"
            guard pid > 0, result[key] == nil else { continue }
            if let cg = smallIconCGImageForProcess(pid: pid, name: name) {
                result[key] = cg
            }
        }
        return result
    }

    @MainActor
    static func smallIconForProcess(pid: Int, name: String) -> NSImage {
        if let cg = smallIconCGImageForProcess(pid: pid, name: name) {
            return NSImage(cgImage: cg, size: NSSize(width: processRowIconPointSize, height: processRowIconPointSize))
        }
        return iconForProcess(pid: pid, name: name)
    }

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
        t.hasInternalBattery = true

        t.cycleCount = (dict["CycleCount"] as? Int) ?? 0
        t.fullChargeCapacityMAh = (dict["AppleRawMaxCapacity"] as? Int) ?? 0
        t.designCapacityMAh = (dict["DesignCapacity"] as? Int) ?? 0
        t.externalConnected = (dict["ExternalConnected"] as? Bool) ?? false
        t.isCharging = (dict["IsCharging"] as? Bool) ?? false
        t.fullyCharged = (dict["FullyCharged"] as? Bool) ?? false
        let permanentFailureFlag = (dict["PermanentFailureStatus"] as? Bool)
            ?? ((dict["PermanentFailureStatus"] as? NSNumber)?.intValue ?? 0 != 0)
        let batteryHealthRaw = (dict["BatteryHealth"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        t.permanentFailure = permanentFailureFlag
            || ["replace now", "replace soon", "check battery", "service battery", "service recommended", "permanent battery failure"].contains(batteryHealthRaw)
        if let tr = dict["TimeRemaining"] as? Int, tr > 0, tr < 65535 {
            t.timeRemainingMinutes = tr
        }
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

        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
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

        let host = mach_host_self()
        defer {
            if host != MACH_PORT_NULL {
                mach_port_deallocate(mach_task_self_, host)
            }
        }

        var pageSize: vm_size_t = 0
        host_page_size(host, &pageSize)
        let ps = Int64(pageSize > 0 ? pageSize : 16384)

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(host, HOST_VM_INFO64, rebound, &count)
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

    private static let excludedInterfacePrefixes = [
        "lo", "utun", "awdl", "llw", "bridge", "anpi", "ap",
        "stf", "gif", "ipsec", "vmnet", "vmenet", "feth", "pktap"
    ]

    private static func isExcludedInterface(_ name: String) -> Bool {
        excludedInterfacePrefixes.contains { name.hasPrefix($0) }
    }

    private static func readPrimaryIPv4Interface() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "com.mirix.cleaner.network" as CFString, nil, nil),
              let prop = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString),
              let dict = prop as? [String: Any],
              let iface = dict["PrimaryInterface"] as? String,
              !iface.isEmpty else {
            return nil
        }
        return iface
    }

    private static func isUsableIPv4(_ ip: String) -> Bool {
        !ip.isEmpty && !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.")
    }

    /// Sums true 64-bit RX/TX byte counters across active physical interfaces via NET_RT_IFLIST2.
    private static func readAggregateNetworkBytes() -> (rxBytes: UInt64, txBytes: UInt64) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var buffer: [UInt8] = []
        var actualLen = 0

        for _ in 0..<3 {
            var needed: size_t = 0
            guard sysctl(&mib, u_int(mib.count), nil, &needed, nil, 0) == 0, needed > 0 else {
                return (0, 0)
            }
            buffer = [UInt8](repeating: 0, count: needed + 4096)
            var size = buffer.count
            let rc = buffer.withUnsafeMutableBytes { raw -> Int32 in
                sysctl(&mib, u_int(mib.count), raw.baseAddress, &size, nil, 0)
            }
            if rc == 0 {
                actualLen = size
                break
            }
            if errno != ENOMEM {
                return (0, 0)
            }
        }
        guard actualLen > 0 else { return (0, 0) }

        var rx: UInt64 = 0
        var tx: UInt64 = 0
        let msgHdrSize = MemoryLayout<if_msghdr>.size
        let msgHdr2Size = MemoryLayout<if_msghdr2>.size
        let sdlDataOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) ?? 8
        let sdlFamilyOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_family) ?? 1
        let sdlNlenOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_nlen) ?? 5

        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + msgHdrSize <= actualLen {
                let hdr = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let msgLen = Int(hdr.ifm_msglen)
                guard msgLen > 0, offset + msgLen <= actualLen else { break }
                defer { offset += msgLen }

                guard Int32(hdr.ifm_type) == RTM_IFINFO2, msgLen >= msgHdr2Size else { continue }
                let ifm2 = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                let flags = ifm2.ifm_flags
                let isUpRunning = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
                let isLoopback = (flags & IFF_LOOPBACK) != 0
                guard isUpRunning, !isLoopback else { continue }

                guard (ifm2.ifm_addrs & RTA_IFP) != 0 else { continue }
                let sdlOffset = offset + msgHdr2Size
                guard sdlOffset + sdlDataOffset <= offset + msgLen else { continue }
                guard raw[sdlOffset + sdlFamilyOffset] == UInt8(AF_LINK) else { continue }
                let nameLen = Int(raw[sdlOffset + sdlNlenOffset])
                let nameOffset = sdlOffset + sdlDataOffset
                guard nameLen > 0, nameOffset + nameLen <= offset + msgLen else { continue }

                let nameSlice = raw[nameOffset..<(nameOffset + nameLen)]
                guard let name = String(bytes: nameSlice, encoding: .utf8),
                      !isExcludedInterface(name) else { continue }

                rx &+= UInt64(ifm2.ifm_data.ifi_ibytes)
                tx &+= UInt64(ifm2.ifm_data.ifi_obytes)
            }
        }
        return (rx, tx)
    }

    /// Reads cumulative 64-bit RX/TX bytes across active physical interfaces, primary IPv4/interface, and VPN state.
    static func readLiveNetworkSnapshot() -> (rxBytes: UInt64, txBytes: UInt64, ipv4: String, primaryInterface: String, vpnActive: Bool) {
        let totals = readAggregateNetworkBytes()
        let storePrimary = readPrimaryIPv4Interface()

        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            return (totals.rxBytes, totals.txBytes, "—", storePrimary ?? "—", false)
        }
        defer { freeifaddrs(ifaddr) }

        var primaryPhysicalIP: String?
        var primaryPhysicalIface: String?
        var primaryVirtualIP: String?
        var primaryVirtualIface: String?
        var fallbackInterface: String?
        var fallbackIP: String?
        var vpnActive = false

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let iface = cur.pointee
            let name = String(cString: iface.ifa_name)
            let flags = Int32(iface.ifa_flags)
            let isUpRunning = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if let addr = iface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if let storePrimary, name == storePrimary, isUpRunning, !isLoopback, isUsableIPv4(ip) {
                        if !isExcludedInterface(name) {
                            primaryPhysicalIP = ip
                            primaryPhysicalIface = name
                        } else {
                            primaryVirtualIP = ip
                            primaryVirtualIface = name
                        }
                    } else if fallbackIP == nil,
                              name.hasPrefix("en"),
                              !isExcludedInterface(name),
                              isUpRunning,
                              !isLoopback,
                              isUsableIPv4(ip) {
                        fallbackInterface = name
                        fallbackIP = ip
                    }
                    if name.hasPrefix("utun"), isUpRunning, isUsableIPv4(ip) {
                        vpnActive = true
                    }
                }
            }
            ptr = iface.ifa_next
        }

        let resolvedIP: String
        let resolvedInterface: String
        if let ip = primaryPhysicalIP, let iface = primaryPhysicalIface {
            resolvedIP = ip
            resolvedInterface = iface
        } else if let ip = fallbackIP, let iface = fallbackInterface {
            resolvedIP = ip
            resolvedInterface = iface
        } else if let ip = primaryVirtualIP, let iface = primaryVirtualIface {
            resolvedIP = ip
            resolvedInterface = iface
        } else {
            resolvedIP = "—"
            resolvedInterface = storePrimary ?? "—"
        }
        return (totals.rxBytes, totals.txBytes, resolvedIP, resolvedInterface, vpnActive)
    }

    /// Reads raw cumulative 64-bit RX/TX bytes across active physical interfaces, primary IPv4, and VPN state.
    static func readLiveNetworkCounters() -> (rxBytes: UInt64, txBytes: UInt64, ipv4: String, vpnActive: Bool) {
        let s = readLiveNetworkSnapshot()
        return (s.rxBytes, s.txBytes, s.ipv4, s.vpnActive)
    }

    /// Reads live Wi-Fi RSSI, PHY standard (Wi-Fi 6), frequency band (5 GHz), and link Mbps via CoreWLAN.
    static func readCoreWLANDetails(existing: WiFiDetails, ipv4: String, vpnActive: Bool, proxy: ProxyInfo?) -> WiFiDetails {
        var d = existing
        d.ipv4 = ipv4
        d.vpnActive = vpnActive
        if let p = proxy, p.enabled == true {
            d.proxy = [p.type, p.host].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        } else {
            d.proxy = "Direct"
        }

        guard let iface = CWWiFiClient.shared().interface() else {
            d.rssi = 0
            d.txRateMbps = 0
            d.phyMode = ""
            d.band = ""
            return d
        }

        let rssi = iface.rssiValue()
        let phyMode = iface.activePHYMode()
        if !iface.powerOn() || rssi >= 0 || phyMode == .modeNone {
            d.rssi = 0
            d.txRateMbps = 0
            d.phyMode = ""
            d.band = ""
            return d
        }

        d.rssi = rssi
        let rate = iface.transmitRate()
        d.txRateMbps = rate > 0 ? Int(rate.rounded()) : 0

        switch phyMode {
        case .mode11ax: d.phyMode = "Wi-Fi 6"
        case .mode11ac: d.phyMode = "Wi-Fi 5"
        case .mode11n: d.phyMode = "Wi-Fi 4"
        case .mode11g, .mode11a, .mode11b: d.phyMode = "Wi-Fi"
        default:
            if #available(macOS 15.0, *), phyMode.rawValue >= 6 {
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
            default: d.band = ""
            }
        } else {
            d.band = ""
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
            if let present = dict["Is Present"] as? Bool, !present { continue }
            guard let pct = dict["Current Capacity"] as? Int else { continue }
            let name = (dict["Name"] as? String) ?? "Accessory"
            let cat = (dict["Accessory Category"] as? String) ?? ""
            let part = (dict["Part Identifier"] as? String) ?? ""
            let isCharging = (dict["Is Charging"] as? Bool) ?? ((dict["Is Charging"] as? Int ?? 0) != 0)
            let idNum = (dict["Power Source ID"] as? Int) ?? found.count
            let lowName = name.lowercased()
            let lowCat = cat.lowercased()

            let symbol: String
            if lowCat.contains("case") || part.lowercased() == "case" || lowName.contains("case") {
                symbol = "airpodspro.chargingcase.wireless"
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

        // Order: Case/iPhone/Input first, AirPods/Headset last (matching Mole's 3-ring battery widget layout)
        found.sort { a, b in
            let aLast = a.symbol == "airpodspro" || a.symbol == "headphones"
            let bLast = b.symbol == "airpodspro" || b.symbol == "headphones"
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
            guard let devices = section["device_connected"] as? [[String: Any]] else { continue }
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
                                isCharging: false
                            ))
                        }
                    } else if lower.contains("iphone"), !seenTypes.contains("iphone") {
                        guard let pct = mainPct else { continue }
                        seenTypes.insert("iphone")
                        found.append(BatteryAccessory(
                            id: "iphone_\(devName)",
                            name: devName,
                            symbol: "iphone",
                            percent: pct,
                            isCharging: false
                        ))
                    } else if let pct = mainPct {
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
        found.sort { a, b in
            let aLast = a.symbol == "airpodspro" || a.symbol == "headphones"
            let bLast = b.symbol == "airpodspro" || b.symbol == "headphones"
            if aLast != bLast { return !aLast }
            return a.id < b.id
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
    ) async -> (items: [NetProcessTraffic], totals: [String: (bin: Double, bout: Double)])? {
        let runningApps = await captureRunningAppMetadata().names

        let res = await ShellRunner.run(
            executable: "/usr/bin/nettop",
            arguments: ["-P", "-L", "1", "-x", "-n", "-J", "bytes_in,bytes_out"],
            timeoutSeconds: 3
        )
        guard res.exitCode == 0 else { return nil }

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
