import Foundation
import IOKit

/// Ultra-fast (<0.15ms, zero subprocesses) native IOKit AppleSMC reader for real-time 1-second hardware telemetry:
/// PSTR system wattage, CPU/GPU/Storage/Airflow/Wi-Fi temperatures, CPU power, and per-fan RPMs.
final class NativeSMCReader: @unchecked Sendable {
    static let shared = NativeSMCReader()

    private let lock = NSLock()
    private var conn: io_connect_t = 0
    private var keyInfoCache: [String: (size: UInt32, type: UInt32)] = [:]

    private init() {
        openIfNeeded()
    }

    deinit {
        if conn != 0 {
            IOServiceClose(conn)
        }
    }

    private func openIfNeeded() {
        guard conn == 0 else { return }
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return }
        defer { IOObjectRelease(svc) }
        var c: io_connect_t = 0
        if IOServiceOpen(svc, mach_task_self_, 0, &c) == KERN_SUCCESS {
            conn = c
        }
    }

    private func fourCC(_ s: String) -> UInt32 {
        let bytes = Array(s.utf8)
        guard bytes.count == 4 else { return 0 }
        return (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
    }

    private func writeUInt32(_ val: UInt32, into buf: inout [UInt8], offset: Int) {
        var v = val.littleEndian
        withUnsafeBytes(of: &v) { raw in
            for i in 0..<4 { buf[offset + i] = raw[i] }
        }
    }

    private func readUInt32(from buf: [UInt8], offset: Int) -> UInt32 {
        var v: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &v) { dst in
            buf.withUnsafeBytes { src in
                memcpy(dst.baseAddress!, src.baseAddress!.advanced(by: offset), 4)
            }
        }
        return UInt32(littleEndian: v)
    }

    private func callSMC(_ input: [UInt8]) -> [UInt8]? {
        guard conn != 0 else { return nil }
        var output = [UInt8](repeating: 0, count: 80)
        var outSize: Int = 80
        let kr = input.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                IOConnectCallStructMethod(conn, 2, inPtr.baseAddress, 80, outPtr.baseAddress, &outSize)
            }
        }
        guard kr == KERN_SUCCESS, output[40] == 0 else { return nil }
        return output
    }

    private func readKeyInfo(_ key: String) -> (size: UInt32, type: UInt32)? {
        if let cached = keyInfoCache[key] { return cached }
        var input = [UInt8](repeating: 0, count: 80)
        writeUInt32(fourCC(key), into: &input, offset: 0)
        input[42] = 9 // kSMCGetKeyInfo
        guard let out = callSMC(input) else { return nil }
        let size = readUInt32(from: out, offset: 28)
        let type = readUInt32(from: out, offset: 32)
        guard size > 0 && size <= 32 else { return nil }
        keyInfoCache[key] = (size, type)
        return (size, type)
    }

    private func readDouble(_ key: String) -> Double? {
        guard let info = readKeyInfo(key) else { return nil }
        var input = [UInt8](repeating: 0, count: 80)
        writeUInt32(fourCC(key), into: &input, offset: 0)
        writeUInt32(info.size, into: &input, offset: 28)
        input[42] = 5 // kSMCReadKey
        guard let out = callSMC(input) else { return nil }

        let fltType = fourCC("flt ")
        let fpe2Type = fourCC("fpe2")
        let sp78Type = fourCC("sp78")
        let ui8Type = fourCC("ui8 ")

        if info.type == fltType && info.size == 4 {
            var f: Float = 0
            _ = withUnsafeMutableBytes(of: &f) { dst in
                out.withUnsafeBytes { src in
                    memcpy(dst.baseAddress!, src.baseAddress!.advanced(by: 48), 4)
                }
            }
            return Double(f)
        } else if info.type == fpe2Type && info.size == 2 {
            return Double((UInt16(out[48]) << 8) | UInt16(out[49])) / 4.0
        } else if info.type == sp78Type && info.size == 2 {
            let signed = Int16(bitPattern: (UInt16(out[48]) << 8) | UInt16(out[49]))
            return Double(signed) / 256.0
        } else if info.type == ui8Type && info.size == 1 {
            return Double(out[48])
        }
        return nil
    }

    private func averageTemp(_ keys: [String]) -> Double {
        var sum = 0.0
        var count = 0
        for k in keys {
            if let v = readDouble(k), v > 10.0 && v < 125.0 {
                sum += v
                count += 1
            }
        }
        return count > 0 ? (sum / Double(count)) : 0.0
    }

    func readSnapshot() -> SMCSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        openIfNeeded()
        guard conn != 0 else { return nil }

        let cpuTemp = averageTemp(["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "TC0P", "TC0D"])
        let gpuTemp = averageTemp(["Tg05", "Tg0D", "Tg0L", "Tg0T", "Tg0f", "Tg0j", "TG0P"])
        let storageTemp = averageTemp(["TH0a", "TH0b", "TH0x", "TH0c", "TN0n"])
        let airflowTemp = averageTemp(["TaRF", "TaLP", "TaLC", "TaRC"])
        let wifiTemp = averageTemp(["TW0P", "Tw0P"])

        let sysW: Double = {
            if let v = readDouble("PSTR"), v > 0.0 && v < 300.0 { return v }
            return 0.0
        }()

        var cpuW = 0.0
        for k in ["PCPC", "PHPC", "PC0C"] {
            if let v = readDouble(k), v > 0.01 && v < 200.0 {
                cpuW = v
                break
            }
        }

        let fanCount = max(0, min(4, Int(readDouble("FNum") ?? 0)))
        let ftst = Int(readDouble("Ftst") ?? 0)

        var fans: [SMCFanReading] = []
        for i in 0..<fanCount {
            let rpm = readDouble("F\(i)Ac") ?? 0
            let mn = readDouble("F\(i)Mn") ?? 0
            let mx = readDouble("F\(i)Mx") ?? 0
            let tg = readDouble("F\(i)Tg") ?? 0
            let md = Int(readDouble("F\(i)Md") ?? 0)
            fans.append(SMCFanReading(index: i, rpm: rpm, min: mn, max: mx, target: tg, mode: md))
        }

        return SMCSnapshot(
            cpuTemp: cpuTemp,
            gpuTemp: gpuTemp,
            storageTemp: storageTemp > 0 ? storageTemp : nil,
            airflowTemp: airflowTemp > 0 ? airflowTemp : nil,
            wifiTemp: wifiTemp > 0 ? wifiTemp : nil,
            systemPower: sysW,
            cpuPower: cpuW > 0 ? cpuW : nil,
            fanCount: fanCount,
            ftst: ftst,
            fans: fans
        )
    }
}
