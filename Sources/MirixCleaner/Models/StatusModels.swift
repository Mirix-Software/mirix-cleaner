import Foundation

struct StatusSnapshot: Codable, Sendable {
    let collectedAt: String?
    let host: String?
    let platform: String?
    let uptime: String?
    let uptimeSeconds: Int64?
    let procs: Int?
    let hardware: HardwareInfo?
    let healthScore: Int?
    let healthScoreMsg: String?
    let cpu: CPUInfo?
    let gpu: [GPUInfo]?
    let memory: MemoryInfo?
    let disks: [DiskInfo]?
    let trashSize: Int64?
    let diskIO: DiskIOInfo?
    let network: [NetworkInfo]?
    let networkHistory: NetworkHistoryInfo?
    let proxy: ProxyInfo?
    let batteries: [BatteryInfo]?
    let thermal: ThermalInfo?
    let bluetooth: [BluetoothInfo]?
    let topProcesses: [ProcessMetric]?

    enum CodingKeys: String, CodingKey {
        case collectedAt = "collected_at"
        case host, platform, uptime
        case uptimeSeconds = "uptime_seconds"
        case procs, hardware
        case healthScore = "health_score"
        case healthScoreMsg = "health_score_msg"
        case cpu, gpu, memory, disks
        case trashSize = "trash_size"
        case diskIO = "disk_io"
        case network
        case networkHistory = "network_history"
        case proxy, batteries, thermal, bluetooth
        case topProcesses = "top_processes"
    }
}

struct HardwareInfo: Codable, Sendable {
    let model: String?
    let cpuModel: String?
    let totalRAM: String?
    let diskSize: String?
    let osVersion: String?
    let refreshRate: String?

    enum CodingKeys: String, CodingKey {
        case model
        case cpuModel = "cpu_model"
        case totalRAM = "total_ram"
        case diskSize = "disk_size"
        case osVersion = "os_version"
        case refreshRate = "refresh_rate"
    }
}

struct CPUInfo: Codable, Sendable {
    let usage: Double?
    let perCore: [Double]?
    let load1: Double?
    let load5: Double?
    let load15: Double?
    let coreCount: Int?
    let logicalCPU: Int?
    let pCoreCount: Int?
    let eCoreCount: Int?

    enum CodingKeys: String, CodingKey {
        case usage
        case perCore = "per_core"
        case load1, load5, load15
        case coreCount = "core_count"
        case logicalCPU = "logical_cpu"
        case pCoreCount = "p_core_count"
        case eCoreCount = "e_core_count"
    }
}

struct GPUInfo: Codable, Sendable {
    let name: String?
    let usage: Double?
    let memoryUsed: Int64?
    let memoryTotal: Int64?
    let coreCount: Int?
    let note: String?

    enum CodingKeys: String, CodingKey {
        case name, usage
        case memoryUsed = "memory_used"
        case memoryTotal = "memory_total"
        case coreCount = "core_count"
        case note
    }
}

struct MemoryInfo: Codable, Sendable {
    let used: Int64?
    let total: Int64?
    let available: Int64?
    let usedPercent: Double?
    let swapUsed: Int64?
    let swapTotal: Int64?
    let cached: Int64?
    let pressure: String?

    enum CodingKeys: String, CodingKey {
        case used, total, available
        case usedPercent = "used_percent"
        case swapUsed = "swap_used"
        case swapTotal = "swap_total"
        case cached, pressure
    }
}

struct DiskInfo: Codable, Sendable {
    let mount: String?
    let device: String?
    let used: Int64?
    let total: Int64?
    let usedPercent: Double?
    let fstype: String?
    let external: Bool?
    let smartStatus: String?
    let purgeable: Int64?

    enum CodingKeys: String, CodingKey {
        case mount, device, used, total
        case usedPercent = "used_percent"
        case fstype, external
        case smartStatus = "smart_status"
        case purgeable
    }
}

struct DiskIOInfo: Codable, Sendable {
    let readRate: Double?
    let writeRate: Double?

    enum CodingKeys: String, CodingKey {
        case readRate = "read_rate"
        case writeRate = "write_rate"
    }
}

struct NetworkInfo: Codable, Sendable {
    let name: String?
    let rxRateMBs: Double?
    let txRateMBs: Double?
    let ip: String?

    enum CodingKeys: String, CodingKey {
        case name
        case rxRateMBs = "rx_rate_mbs"
        case txRateMBs = "tx_rate_mbs"
        case ip
    }
}

struct NetworkHistoryInfo: Codable, Sendable {
    let rxHistory: [Double]?
    let txHistory: [Double]?

    enum CodingKeys: String, CodingKey {
        case rxHistory = "rx_history"
        case txHistory = "tx_history"
    }
}

struct ProxyInfo: Codable, Sendable {
    let enabled: Bool?
    let type: String?
    let host: String?
}

struct BatteryInfo: Codable, Sendable {
    let percent: Double?
    let status: String?
    let timeLeft: String?
    let health: String?
    let cycleCount: Int?
    let capacity: Int?

    enum CodingKeys: String, CodingKey {
        case percent, status
        case timeLeft = "time_left"
        case health
        case cycleCount = "cycle_count"
        case capacity
    }
}

struct ThermalInfo: Codable, Sendable {
    let cpuTemp: Double?
    let gpuTemp: Double?
    let batteryTemp: Double?
    let fanSpeed: Int?
    let fanCount: Int?
    let systemPower: Double?
    let adapterPower: Double?
    let batteryPower: Double?

    enum CodingKeys: String, CodingKey {
        case cpuTemp = "cpu_temp"
        case gpuTemp = "gpu_temp"
        case batteryTemp = "battery_temp"
        case fanSpeed = "fan_speed"
        case fanCount = "fan_count"
        case systemPower = "system_power"
        case adapterPower = "adapter_power"
        case batteryPower = "battery_power"
    }
}

struct BluetoothInfo: Codable, Sendable, Identifiable {
    var id: String { name ?? UUID().uuidString }
    let name: String?
    let connected: Bool?
    let battery: String?
}

struct ProcessMetric: Codable, Sendable, Identifiable {
    var id: Int { pid ?? 0 }
    let pid: Int?
    let ppid: Int?
    let name: String?
    let secondaryName: String?
    let command: String?
    let cpu: Double?
    let memory: Double?
    let memoryBytes: Int64?
    let childCount: Int?
    let powerImpact: Double?

    enum CodingKeys: String, CodingKey {
        case pid, ppid, name, secondaryName, command, cpu, memory
        case memoryBytes = "memory_bytes"
        case childCount = "child_count"
        case powerImpact = "power_impact"
    }

    init(
        pid: Int?,
        ppid: Int?,
        name: String?,
        secondaryName: String? = nil,
        command: String?,
        cpu: Double?,
        memory: Double?,
        memoryBytes: Int64?,
        childCount: Int? = nil,
        powerImpact: Double? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.name = name
        self.secondaryName = secondaryName
        self.command = command
        self.cpu = cpu
        self.memory = memory
        self.memoryBytes = memoryBytes
        self.childCount = childCount
        self.powerImpact = powerImpact
    }
}

struct MemoryBreakdown: Sendable {
    var appBytes: Int64 = 0
    var wiredBytes: Int64 = 0
    var compressedBytes: Int64 = 0
    var usedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var usedPercent: Double = 0
    var pressureLabel: String = "normal"
}

struct WiFiDetails: Sendable {
    var ipv4: String = "—"
    var publicIP: String = "—"
    var location: String = "—"
    var countryFlag: String = ""
    var isp: String = "—"
    var proxy: String = "Direct"
    var rssi: Int = 0
    var phyMode: String = ""
    var band: String = ""
    var txRateMbps: Int = 0
    var vpnActive: Bool = false

    var signalSummary: String {
        guard rssi < 0 else { return "—" }
        let quality: String
        if rssi >= -55 { quality = "Strong" }
        else if rssi >= -70 { quality = "Good" }
        else if rssi >= -80 { quality = "Fair" }
        else { quality = "Weak" }
        return "\(quality) · \(rssi) dBm"
    }

    var linkSummary: String {
        var parts: [String] = []
        if !phyMode.isEmpty { parts.append(phyMode) }
        if !band.isEmpty { parts.append(band) }
        if txRateMbps > 0 { parts.append("\(txRateMbps) Mbps") }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }
}

struct BatteryAccessory: Identifiable, Sendable {
    let id: String
    let name: String
    let symbol: String
    let percent: Int
    let isCharging: Bool
}

struct ProcessBreadcrumb: Identifiable, Sendable {
    let id = UUID()
    let name: String
    let pid: Int
}

struct ProcessChildEntry: Identifiable, Sendable {
    var id: Int { pid }
    let name: String
    let pid: Int
    let cpu: Double
    let memoryBytes: Int64
}

struct ProcessDetailSnapshot: Identifiable, Sendable {
    var id: Int { pid }
    let pid: Int
    let name: String
    let processCount: Int
    let totalCPU: Double
    let totalMemBytes: Int64
    let user: String
    let startedBy: String
    let parentChain: [ProcessBreadcrumb]
    let threads: Int
    let openFiles: Int
    let startedAgo: String
    let diskReadBytes: Int64
    let diskWriteBytes: Int64
    let executablePath: String
    let commandLine: String
    let workingDirectory: String
    let warnings: [String]
    let children: [ProcessChildEntry]
    let extraCount: Int
    let extraMemBytes: Int64

    var summaryText: String {
        var lines: [String] = [
            "\(name) (PID \(pid))",
            "\(processCount) processes · CPU \(String(format: "%.1f%%", totalCPU)) · MEM \(ByteFormatter.formatMemoryShort(totalMemBytes)) · \(user)",
            "Threads: \(threads) · Open Files: \(openFiles) · Started: \(startedAgo)",
            "Disk I/O: Read \(ByteFormatter.format(diskReadBytes)) · Write \(ByteFormatter.format(diskWriteBytes))",
            "Executable: \(executablePath)",
            "Command: \(commandLine)",
            "Working Directory: \(workingDirectory)"
        ]
        if !warnings.isEmpty {
            lines.append("Notes: \(warnings.joined(separator: "; "))")
        }
        return lines.joined(separator: "\n")
    }
}

struct MoleHistoryPayload: Codable, Sendable {
    let totalCleanedKB: Int64?
    let totalFiles: Int?
    let entries: [MoleHistoryEntry]?

    enum CodingKeys: String, CodingKey {
        case totalCleanedKB = "total_cleaned_kb"
        case totalFiles = "total_files"
        case entries
    }
}

struct MoleHistoryEntry: Codable, Sendable, Identifiable {
    var id: String { "\(timestamp ?? "")_\(path ?? "")" }
    let timestamp: String?
    let mode: String?
    let status: String?
    let sizeKB: Int64?
    let path: String?

    enum CodingKeys: String, CodingKey {
        case timestamp, mode, status
        case sizeKB = "size_kb"
        case path
    }
}

struct CleanHistoryStats: Sendable {
    var totalCleanedBytes: Int64 = 0
    var uninstalledCount: Int = 0
    var optimizedCount: Int = 0
}

enum ProcessSortColumn: String, CaseIterable, Identifiable, Sendable {
    case name = "NAME"
    case memory = "MEM"
    case cpu = "% CPU"
    case power = "PWR"
    case pid = "PID"

    var id: String { rawValue }
}
