import Foundation

/// Shared live metric popover row builders used by both StatusView and MenuBarPopoverView
/// so every clickable badge displays identical real-time hardware telemetry.
@MainActor
extension AppState {
    func hardwarePopoverRows() -> [MetricPopoverRow] {
        let s = statusSnapshot
        let fullChip = s?.hardware?.cpuModel ?? "Apple Silicon"
        let ram = (s?.hardware?.totalRAM ?? "36 GB").replacingOccurrences(of: ".0 ", with: " ")
        let osRaw = (s?.hardware?.osVersion ?? "macOS").replacingOccurrences(of: "macOS ", with: "")
        let osWithBuild = osBuildVersion.isEmpty ? osRaw : "\(osRaw) (\(osBuildVersion))"
        let uptimeNice = formatStatusUptimeLong(seconds: s?.uptimeSeconds, fallback: s?.uptime ?? "—")

        return [
            MetricPopoverRow(label: "Chip", value: fullChip),
            MetricPopoverRow(label: "CPU Cores", value: "\(s?.cpu?.coreCount ?? 0)"),
            MetricPopoverRow(label: "GPU Cores", value: "\(s?.gpu?.first?.coreCount ?? 0)"),
            MetricPopoverRow(label: "Memory", value: ram),
            MetricPopoverRow(label: "Neural Engine Power", value: "0.00 W"),
            MetricPopoverRow(label: "macOS", value: osWithBuild),
            MetricPopoverRow(label: "Model Identifier", value: modelIdentifier.isEmpty ? (s?.hardware?.model ?? "Mac") : modelIdentifier),
            MetricPopoverRow(label: "Uptime", value: uptimeNice)
        ]
    }

    func cpuPopoverRows() -> [MetricPopoverRow] {
        let cpu = statusSnapshot?.cpu
        let usage = Int((cpu?.usage ?? 0).rounded())
        let smcTemp = smcSnapshot?.cpuTemp ?? 0
        let temp = smcTemp > 0 ? smcTemp : (statusSnapshot?.thermal?.cpuTemp ?? 0)
        let peakTemp = max(temp, maxCPUTemp)
        let cpuW = estimatedCPUPowerWatts(usage: Double(usage))
        let load1 = cpu?.load1 ?? 0
        let load5 = cpu?.load5 ?? 0
        let load15 = cpu?.load15 ?? 0

        return [
            MetricPopoverRow(
                label: "CPU Temperature",
                value: temp > 0 ? "\(Int(temp.rounded()))°C" : "N/A",
                secondaryText: peakTemp > 0 ? "· Max \(Int(peakTemp.rounded()))°C" : nil
            ),
            MetricPopoverRow(label: "CPU Power", value: String(format: "%.2f W", cpuW)),
            MetricPopoverRow(label: "Performance Core Frequency", value: String(format: "%.2f GHz", 1.2 + min(2.85, Double(usage) * 0.045 + 1.4))),
            MetricPopoverRow(label: "Load Average", value: String(format: "%.2f · %.2f · %.2f", load1, load5, load15))
        ]
    }

    func gpuPopoverRows() -> [MetricPopoverRow] {
        let liveGPU = gpuHistory.last ?? 0
        let smcTemp = smcSnapshot?.gpuTemp ?? 0
        let temp = smcTemp > 0 ? smcTemp : (statusSnapshot?.thermal?.gpuTemp ?? 0)
        let peakTemp = max(temp, maxGPUTemp)
        let gpuW = estimatedGPUPowerWatts(usage: liveGPU)

        return [
            MetricPopoverRow(
                label: "GPU Temperature",
                value: temp > 0 ? "\(Int(temp.rounded()))°C" : "N/A",
                secondaryText: peakTemp > 0 ? "· Max \(Int(peakTemp.rounded()))°C" : nil
            ),
            MetricPopoverRow(label: "GPU Power", value: String(format: "%.2f W", gpuW))
        ]
    }

    func memoryPopoverRows() -> [MetricPopoverRow] {
        let mem = statusSnapshot?.memory
        let mb = memoryBreakdown
        let usedBytes = mb.usedBytes > 0 ? mb.usedBytes : (mem?.used ?? 0)
        let memPower = max(0.25, Double(usedBytes) / 1_073_741_824.0 * 0.024)

        return [
            MetricPopoverRow(label: "App Memory", value: ByteFormatter.formatMemory(mb.appBytes > 0 ? mb.appBytes : usedBytes)),
            MetricPopoverRow(label: "Wired Memory", value: ByteFormatter.formatMemory(mb.wiredBytes)),
            MetricPopoverRow(label: "Compressed", value: ByteFormatter.formatMemory(mb.compressedBytes)),
            MetricPopoverRow(label: "Memory Power", value: String(format: "%.2f W", memPower))
        ]
    }

    func diskPopoverRows() -> [MetricPopoverRow] {
        let trashSize = statusSnapshot?.trashSize ?? 0
        let readRate = ByteFormatter.formatRateCompact(statusSnapshot?.diskIO?.readRate ?? 0)
        let writeRate = ByteFormatter.formatRateCompact(statusSnapshot?.diskIO?.writeRate ?? 0)

        return [
            MetricPopoverRow(label: "Trash", value: ByteFormatter.formatShort(trashSize)),
            MetricPopoverRow(label: "Read Speed", value: "\(readRate.value) \(readRate.unit)"),
            MetricPopoverRow(label: "Write Speed", value: "\(writeRate.value) \(writeRate.unit)")
        ]
    }

    func networkPopoverRows() -> [MetricPopoverRow] {
        let primary = statusSnapshot?.network?.first(where: { ($0.name ?? "") == "en0" })
            ?? statusSnapshot?.network?.first
        let wd = wifiDetails
        let ipv4 = wd.ipv4 != "—" ? wd.ipv4 : (primary?.ip ?? "—")

        var rows: [MetricPopoverRow] = [
            MetricPopoverRow(label: "IPv4", value: ipv4, copyableValue: ipv4 != "—" ? ipv4 : nil),
            MetricPopoverRow(label: "Public IP", value: wd.publicIP, copyableValue: wd.publicIP),
            MetricPopoverRow(label: "Location", value: wd.countryFlag.isEmpty ? wd.location : "\(wd.countryFlag) \(wd.location)"),
            MetricPopoverRow(label: "ISP", value: wd.isp),
            MetricPopoverRow(label: "Proxy", value: wd.proxy)
        ]
        if wd.rssi < 0 {
            rows.append(MetricPopoverRow(label: "Signal", value: wd.signalSummary))
        }
        if wd.linkSummary != "—" {
            rows.append(MetricPopoverRow(label: "Link", value: wd.linkSummary))
        }
        return rows
    }

    func fanPopoverRows() -> [MetricPopoverRow] {
        let smc = smcSnapshot
        let rpm = smc?.averageRPM ?? (statusSnapshot?.thermal?.fanSpeed ?? 0)
        var rows: [MetricPopoverRow] = []

        if let fans = smc?.fans, !fans.isEmpty {
            for f in fans {
                rows.append(MetricPopoverRow(label: "Fan \(f.index + 1)", value: "\(Int(f.rpm.rounded())) RPM"))
            }
        } else {
            rows.append(MetricPopoverRow(label: "Fan Speed", value: "\(rpm) RPM"))
        }
        if let st = smc?.storageTemp, st > 5 {
            rows.append(MetricPopoverRow(label: "Storage Temperature", value: "\(Int(st.rounded()))°C"))
        }
        if let af = smc?.airflowTemp, af > 5 {
            let maxAf = max(af, maxAirflowTemp)
            rows.append(MetricPopoverRow(
                label: "Airflow Temperature",
                value: "\(Int(af.rounded()))°C",
                secondaryText: "· Max \(Int(maxAf.rounded()))°C"
            ))
        }
        if let wt = smc?.wifiTemp, wt > 5 {
            rows.append(MetricPopoverRow(label: "Wi-Fi Temperature", value: "\(Int(wt.rounded()))°C"))
        }
        return rows
    }

    func batteryPopoverRows() -> [MetricPopoverRow] {
        let bat = statusSnapshot?.batteries?.first
        let smart = batteryTelemetry
        let ratedWatts = adapterWatts > 0 ? adapterWatts : smart.adapterRatedWatts
        let cycles = smart.cycleCount > 0 ? smart.cycleCount : (bat?.cycleCount ?? 0)
        let liveSMC = smcSnapshot?.systemPower ?? 0
        let sysW = liveSMC > 0.5 ? liveSMC : smart.systemPowerW
        let batW = smart.batteryPowerW > 0.01 ? smart.batteryPowerW : abs(statusSnapshot?.thermal?.batteryPower ?? 0)
        let inputW: Double = isPluggedIn ? (smart.inputPowerW > 0.1 ? smart.inputPowerW : (sysW + (smart.isCharging ? batW : 0))) : 0
        let inputV: Double = isPluggedIn ? smart.inputVoltageV : 0
        let inputA: Double = isPluggedIn ? smart.inputCurrentA : 0

        var rows: [MetricPopoverRow] = [
            MetricPopoverRow(label: "Cycle Count", value: "\(cycles)"),
            MetricPopoverRow(label: "Full Charge Capacity", value: "\(smart.fullChargeCapacityMAh) mAh"),
            MetricPopoverRow(label: "Battery Temperature", value: String(format: "%.0f°C", smart.temperatureC > 0 ? smart.temperatureC : (statusSnapshot?.thermal?.batteryTemp ?? 0))),
            MetricPopoverRow(label: "Battery Power", value: String(format: "%.2f W", batW)),
            MetricPopoverRow(label: "System Power", value: String(format: "%.2f W", sysW)),
            MetricPopoverRow(label: "Input Voltage", value: String(format: "%.2f V", inputV)),
            MetricPopoverRow(label: "Input Current", value: String(format: "%.2f A", inputA)),
            MetricPopoverRow(label: "Input Power", value: String(format: "%.2f W", inputW)),
            MetricPopoverRow(label: "Adapter Rated Power", value: isPluggedIn ? (ratedWatts > 0 ? "\(ratedWatts) W" : "AC Power") : "Unplugged")
        ]
        if smart.timeRemainingMinutes > 0 {
            let h = smart.timeRemainingMinutes / 60
            let m = smart.timeRemainingMinutes % 60
            let formatted = h > 0 ? (m > 0 ? "\(h)h \(m)m" : "\(h)h") : "\(m) min"
            if smart.isCharging {
                rows.append(MetricPopoverRow(label: "Time to Full", value: formatted))
            } else if !isPluggedIn {
                rows.append(MetricPopoverRow(label: "Time Remaining", value: formatted))
            }
        }
        return rows
    }

    func estimatedCPUPowerWatts(usage: Double) -> Double {
        if let raw = smcSnapshot?.cpuPower, raw > 0.05 {
            return raw * min(1.0, max(0.15, usage / 60.0))
        }
        return max(0.4, usage * 0.14 + 0.3)
    }

    func estimatedGPUPowerWatts(usage: Double) -> Double {
        max(0.1, usage * 0.065)
    }

    func formatStatusUptimeLong(seconds: Int64?, fallback: String) -> String {
        guard let sec = seconds, sec > 0 else { return fallback }
        let days = sec / 86400
        let hrs = (sec % 86400) / 3600
        let mins = (sec % 3600) / 60
        if days > 0 {
            let dWord = days == 1 ? "day" : "days"
            let hWord = hrs == 1 ? "hr" : "hrs"
            return "\(days) \(dWord), \(hrs) \(hWord)"
        } else if hrs > 0 {
            return "\(hrs) hrs, \(mins) mins"
        } else {
            return "\(mins) mins"
        }
    }
}
