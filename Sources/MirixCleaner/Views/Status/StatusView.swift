import SwiftUI
import AppKit

struct StatusView: View {
    @Bindable var state: AppState
    @State private var hoveredProcessPID: Int? = nil
    @State private var openMenuPID: Int? = nil
    @State private var showLowLagPopover: Bool = false
    @FocusState private var searchFieldFocused: Bool

    private var palette: PlanetPalette { AppTheme.palette(for: .status) }

    var body: some View {
        GeometryReader { geo in
            let rowSpacing: CGFloat = 12
            let contentWidth = max(600, geo.size.width - 48)
            let usable = contentWidth - rowSpacing * 3
            let wideCol = usable * 0.312
            let narrowCol = usable * 0.2293

            VStack(spacing: 12) {
                // Row 1: HEALTH + CPU + GPU + MEMORY
                HStack(spacing: rowSpacing) {
                    healthCard
                        .frame(width: wideCol, height: 170)
                    cpuCard
                        .frame(width: narrowCol, height: 170)
                    gpuCard
                        .frame(width: narrowCol, height: 170)
                    memoryCard
                        .frame(width: narrowCol, height: 170)
                }

                // Row 2: BATTERY + FREE SPACE + NETWORK + FAN
                HStack(spacing: rowSpacing) {
                    batteryCard
                        .frame(width: wideCol, height: 170)
                    diskCard
                        .frame(width: narrowCol, height: 170)
                    networkCard
                        .frame(width: narrowCol, height: 170)
                    fanCard
                        .frame(width: narrowCol, height: 170)
                }

                // Bottom Sortable Processes Table
                processesCard
                    .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 18)
        }
    }

    // MARK: - Row 1 Cards

    private var healthCard: some View {
        let s = state.statusSnapshot
        let score = s?.healthScore ?? 94
        let label = score >= 90 ? "Excellent" : (score >= 75 ? "Good" : "Fair")
        let fullChip = s?.hardware?.cpuModel ?? "Apple Silicon"
        let chip = fullChip.replacingOccurrences(of: "Apple ", with: "")
        let ram = (s?.hardware?.totalRAM ?? "36 GB").replacingOccurrences(of: ".0 ", with: " ")
        let osRaw = (s?.hardware?.osVersion ?? "macOS").replacingOccurrences(of: "macOS ", with: "")
        let osWithBuild = state.osBuildVersion.isEmpty ? osRaw : "\(osRaw) (\(state.osBuildVersion))"
        let uptimeNice = formatUptimeLong(seconds: s?.uptimeSeconds, fallback: s?.uptime ?? "—")
        let penalty = max(0, 100 - score)
        let subMessage: String = {
            if penalty > 0, (s?.uptimeSeconds ?? 0) > 86400 * 7 {
                return "Long time since restart, -\(penalty) pts"
            }
            return s?.healthScoreMsg ?? "System running smoothly"
        }()

        let hardwareRows: [MetricPopoverRow] = [
            MetricPopoverRow(label: "Chip", value: fullChip),
            MetricPopoverRow(label: "CPU Cores", value: "\(s?.cpu?.coreCount ?? 0)"),
            MetricPopoverRow(label: "GPU Cores", value: "\(s?.gpu?.first?.coreCount ?? 0)"),
            MetricPopoverRow(label: "Memory", value: ram),
            MetricPopoverRow(label: "Neural Engine Power", value: "0.00 W"),
            MetricPopoverRow(label: "macOS", value: osWithBuild),
            MetricPopoverRow(label: "Model Identifier", value: state.modelIdentifier.isEmpty ? (s?.hardware?.model ?? "Mac") : state.modelIdentifier),
            MetricPopoverRow(label: "Uptime", value: uptimeNice)
        ]

        return BentoCard(fill: palette.cardFill, border: palette.cardBorder, cornerRadius: 15, padding: 15) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "sun.max")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(hex: 0x5BC489))
                    Text("HEALTH")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(Color(hex: 0x5BC489))
                    Spacer()
                    ClickableBadgePill(text: chip, rows: hardwareRows)
                }

                Spacer(minLength: 4)

                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text("\(score)")
                                .font(.system(size: 32, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(Color.white)
                            Text(label)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.82))
                        }

                        Text(subMessage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.white.opacity(0.62))
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)
                    }

                    Spacer(minLength: 4)

                    CelestialPlanetView(planet: .sun, size: 78, isScanning: false)
                }

                Spacer(minLength: 4)

                Text("up \(uptimeNice)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.56))
            }
        }
    }

    private var cpuCard: some View {
        let cpu = state.statusSnapshot?.cpu
        let usage = Int((cpu?.usage ?? 0).rounded())
        let smcTemp = state.smcSnapshot?.cpuTemp ?? 0
        let temp = smcTemp > 0 ? smcTemp : (state.statusSnapshot?.thermal?.cpuTemp ?? 0)
        let peakTemp = max(temp, state.maxCPUTemp)
        let cores = cpu?.perCore ?? Array(repeating: 4.0, count: 14)
        let eCores = cpu?.eCoreCount ?? 4
        let coreCount = cpu?.coreCount ?? cores.count
        let cpuW = estimatedCPUPower(usage: Double(usage))
        let load1 = cpu?.load1 ?? 0
        let load5 = cpu?.load5 ?? 0
        let load15 = cpu?.load15 ?? 0

        let cpuRows: [MetricPopoverRow] = [
            MetricPopoverRow(
                label: "CPU Temperature",
                value: temp > 0 ? "\(Int(temp.rounded()))°C" : "N/A",
                secondaryText: peakTemp > 0 ? "· Max \(Int(peakTemp.rounded()))°C" : nil
            ),
            MetricPopoverRow(label: "CPU Power", value: String(format: "%.2f W", cpuW)),
            MetricPopoverRow(label: "Performance Core Frequency", value: String(format: "%.2f GHz", 1.2 + min(2.85, Double(usage) * 0.045 + 1.4))),
            MetricPopoverRow(label: "Load Average", value: String(format: "%.2f · %.2f · %.2f", load1, load5, load15))
        ]

        return BentoCard(fill: palette.cardFill, border: palette.cardBorder, cornerRadius: 15, padding: 15) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 5) {
                        Image(systemName: "cpu")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(hex: 0x5BC489))
                        Text("CPU")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.white.opacity(0.76))
                    }
                    Spacer()
                    ClickableBadgePill(text: temp > 0 ? "\(Int(temp.rounded()))°C" : "\(coreCount)C", rows: cpuRows)
                }

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(usage)")
                        .font(.system(size: 30, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("%")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 10)

                Spacer(minLength: 6)

                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(Array(cores.prefix(16).enumerated()), id: \.offset) { idx, val in
                        let h = val < 4 ? 1.5 : max(3.0, 30.0 * min(1.0, val / 100.0))
                        let barColor: Color = val > 78
                            ? AppTheme.amber
                            : (idx < eCores ? Color(hex: 0x5592E2) : Color(hex: 0x4DCB86))
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(barColor)
                            .frame(maxWidth: .infinity)
                            .frame(height: h)
                    }
                }
                .frame(height: 30, alignment: .bottom)

                Spacer(minLength: 10)

                Text("\(usage < 25 ? "idle" : (usage <= 65 ? "normal" : "high")) · \(String(format: "%.1fW", cpuW))")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.56))
                    .lineLimit(1)
            }
        }
    }

    private var gpuCard: some View {
        let gpu = state.statusSnapshot?.gpu?.first
        let liveGPU = state.gpuHistory.last ?? 0
        let usage = Int(liveGPU.rounded())
        let smcTemp = state.smcSnapshot?.gpuTemp ?? 0
        let temp = smcTemp > 0 ? smcTemp : (state.statusSnapshot?.thermal?.gpuTemp ?? 0)
        let peakTemp = max(temp, state.maxGPUTemp)
        let cores = gpu?.coreCount ?? 0
        let gpuW = estimatedGPUPower(usage: liveGPU)

        let gpuRows: [MetricPopoverRow] = [
            MetricPopoverRow(
                label: "GPU Temperature",
                value: temp > 0 ? "\(Int(temp.rounded()))°C" : "N/A",
                secondaryText: peakTemp > 0 ? "· Max \(Int(peakTemp.rounded()))°C" : nil
            ),
            MetricPopoverRow(label: "GPU Power", value: String(format: "%.2f W", gpuW))
        ]

        return BentoCard(fill: palette.cardFill, border: palette.cardBorder, cornerRadius: 15, padding: 15) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 5) {
                        GPUCardIcon(color: Color(hex: 0xDE9C4B), size: 11.5)
                        Text("GPU")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.white.opacity(0.76))
                    }
                    Spacer()
                    ClickableBadgePill(text: temp > 0 ? "\(Int(temp.rounded()))°C" : "\(cores)C", rows: gpuRows)
                }

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(usage)")
                        .font(.system(size: 30, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("%")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 10)

                Spacer(minLength: 4)

                SparklineView(
                    values: state.gpuHistory,
                    color: Color(hex: 0xE2A052),
                    fillGradient: true,
                    minMaxFixed: 0...100
                )
                .frame(height: 32)

                Spacer(minLength: 8)

                Text("\(usage < 15 ? "idle" : (usage <= 65 ? "normal" : "high")) · \(String(format: "%.1fW", gpuW))")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.56))
                    .lineLimit(1)
            }
        }
    }

    private var memoryCard: some View {
        let mem = state.statusSnapshot?.memory
        let mb = state.memoryBreakdown
        let pct = Int((mb.totalBytes > 0 ? mb.usedPercent : (mem?.usedPercent ?? 0)).rounded())
        let usedBytes = mb.usedBytes > 0 ? mb.usedBytes : (mem?.used ?? 0)
        let usedStr = ByteFormatter.formatMemory(usedBytes)
        let swapStr = ByteFormatter.formatMemory(mem?.swapUsed ?? 0)
        let pressure = mb.totalBytes > 0 ? mb.pressureLabel : (mem?.pressure ?? "normal").lowercased()
        let memPower = max(0.25, Double(usedBytes) / 1_073_741_824.0 * 0.024)

        let memRows: [MetricPopoverRow] = [
            MetricPopoverRow(label: "App Memory", value: ByteFormatter.formatMemory(mb.appBytes > 0 ? mb.appBytes : usedBytes)),
            MetricPopoverRow(label: "Wired Memory", value: ByteFormatter.formatMemory(mb.wiredBytes)),
            MetricPopoverRow(label: "Compressed", value: ByteFormatter.formatMemory(mb.compressedBytes)),
            MetricPopoverRow(label: "Memory Power", value: String(format: "%.2f W", memPower))
        ]

        return BentoCard(fill: palette.cardFill, border: palette.cardBorder, cornerRadius: 15, padding: 15) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: "memorychip")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(hex: 0xE2C15B))
                        Text("MEMORY")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.white.opacity(0.76))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: 4)
                    ClickableBadgePill(text: "Pressure \(pressure)", rows: memRows)
                }

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(pct)")
                        .font(.system(size: 30, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("%")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 10)

                Spacer(minLength: 4)

                SparklineView(
                    values: state.memHistory,
                    color: Color(hex: 0xE2C15B),
                    fillGradient: true,
                    minMaxFixed: 0...100
                )
                .frame(height: 32)

                Spacer(minLength: 8)

                Text("\(usedStr) · \(swapStr) swap")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.56))
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Row 2 Cards

    private var batteryCard: some View {
        let bat = state.statusSnapshot?.batteries?.first
        let smart = state.batteryTelemetry
        let pct = Int((smart.currentPercent > 0 ? smart.currentPercent : (bat?.percent ?? 100)).rounded())
        let isPlugged = state.isPluggedIn
        let ratedWatts = state.adapterWatts > 0 ? state.adapterWatts : smart.adapterRatedWatts
        let cap = bat?.capacity ?? (smart.designCapacityMAh > 0 ? Int(Double(smart.fullChargeCapacityMAh) / Double(smart.designCapacityMAh) * 100) : 100)
        let cycles = smart.cycleCount > 0 ? smart.cycleCount : (bat?.cycleCount ?? 0)
        let liveSMC = state.smcSnapshot?.systemPower ?? 0
        let inputW = liveSMC > 0.5 ? liveSMC : (smart.inputPowerW > 0.1 ? smart.inputPowerW : smart.systemPowerW)
        let sysW = liveSMC > 0.5 ? liveSMC : smart.systemPowerW
        let batW = smart.batteryPowerW > 0.01 ? smart.batteryPowerW : abs(state.statusSnapshot?.thermal?.batteryPower ?? 0)

        let batteryRows: [MetricPopoverRow] = [
            MetricPopoverRow(label: "Cycle Count", value: "\(cycles)"),
            MetricPopoverRow(label: "Full Charge Capacity", value: "\(smart.fullChargeCapacityMAh) mAh"),
            MetricPopoverRow(label: "Battery Temperature", value: String(format: "%.0f°C", smart.temperatureC > 0 ? smart.temperatureC : (state.statusSnapshot?.thermal?.batteryTemp ?? 0))),
            MetricPopoverRow(label: "Battery Power", value: String(format: "%.2f W", batW)),
            MetricPopoverRow(label: "System Power", value: String(format: "%.2f W", sysW)),
            MetricPopoverRow(label: "Input Voltage", value: String(format: "%.2f V", smart.inputVoltageV)),
            MetricPopoverRow(label: "Input Current", value: String(format: "%.2f A", smart.inputCurrentA)),
            MetricPopoverRow(label: "Input Power", value: String(format: "%.2f W", inputW)),
            MetricPopoverRow(label: "Adapter Rated Power", value: ratedWatts > 0 ? "\(ratedWatts) W" : "Unplugged")
        ]

        let footerText: String = {
            if isPlugged {
                if smart.fullyCharged || pct >= 100 {
                    return "\(String(format: "%.0fW", inputW)) from the adapter, battery full"
                } else if smart.isCharging && batW > 0.2 {
                    return "\(String(format: "%.0fW", inputW)) from the adapter, \(String(format: "%.1fW", batW)) of it charging the battery"
                } else {
                    return "\(String(format: "%.0fW", inputW)) from the adapter"
                }
            }
            return "On battery · \(String(format: "%.1fW", sysW > 0.5 ? sysW : batW))\(bat?.timeLeft.map { " · \($0) left" } ?? "")"
        }()

        return BentoCard(fill: palette.cardFill, border: palette.cardBorder, cornerRadius: 15, padding: 15) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: "battery.100")
                            .font(.system(size: 12))
                            .foregroundStyle(Color(hex: 0x5BC489))
                        Text("BATTERY")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.white.opacity(0.82))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text("\(cycles) cycles")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.58))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                    ClickableBadgePill(text: "\(cap)% Health", rows: batteryRows)
                }

                HStack(alignment: .center) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("\(pct)")
                            .font(.system(size: 30, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                        Text("%")
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.60))
                        if ratedWatts > 0 && isPlugged {
                            HStack(spacing: 2) {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 11))
                                Text("\(ratedWatts)W")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(Color.white.opacity(0.76))
                            .padding(.leading, 4)
                        }
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        deviceRing(symbol: "laptopcomputer", fraction: Double(pct) / 100.0, showBolt: false, tip: "MacBook · \(pct)%")
                        ForEach(state.batteryAccessories) { acc in
                            deviceRing(
                                symbol: acc.symbol,
                                fraction: Double(acc.percent) / 100.0,
                                showBolt: acc.isCharging,
                                tip: "\(acc.name) · \(acc.percent)%"
                            )
                        }
                    }
                }
                .padding(.top, 6)

                Spacer(minLength: 4)

                SparklineView(
                    values: state.powerHistory,
                    color: Color(hex: 0x5BE2A2),
                    fillGradient: true,
                    minFloor: 8.0,
                    autoBaselinePad: true
                )
                .frame(height: 34)

                Spacer(minLength: 8)

                Text(footerText)
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.58))
                    .lineLimit(1)
            }
        }
    }

    private func deviceRing(symbol: String, fraction: Double, showBolt: Bool, tip: String) -> some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.14), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: min(1.0, max(0.08, fraction)))
                .stroke(Color(hex: 0x5BC489), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: symbol)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.84))
            if showBolt {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Color(hex: 0x5BE2A2))
                    .offset(y: -15)
            }
        }
        .frame(width: 31, height: 31)
        .help(tip)
    }

    private var diskCard: some View {
        let disk = state.statusSnapshot?.disks?.first
        let total = disk?.total ?? state.analyzeDiskTotal
        let used = disk?.used ?? state.analyzeDiskUsed
        let free = max(0, total - used)
        let pct = Int((disk?.usedPercent ?? (total > 0 ? Double(used) / Double(total) * 100 : 0)).rounded())
        let trashSize = state.statusSnapshot?.trashSize ?? 0
        let readRate = ByteFormatter.formatRateCompact(state.statusSnapshot?.diskIO?.readRate ?? 0)
        let writeRate = ByteFormatter.formatRateCompact(state.statusSnapshot?.diskIO?.writeRate ?? 0)

        let diskRows: [MetricPopoverRow] = [
            MetricPopoverRow(label: "Trash", value: ByteFormatter.formatShort(trashSize)),
            MetricPopoverRow(label: "Read Speed", value: "\(readRate.value) \(readRate.unit)"),
            MetricPopoverRow(label: "Write Speed", value: "\(writeRate.value) \(writeRate.unit)")
        ]

        return BentoCard(fill: palette.cardFill, border: palette.cardBorder, cornerRadius: 15, padding: 15) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: "cylinder.split.1x2")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(hex: 0x6F9FE5))
                        Text("FREE SPACE")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(Color.white.opacity(0.76))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: 4)
                    ClickableBadgePill(text: ByteFormatter.formatShort(total), rows: diskRows)
                }

                let freeStr = ByteFormatter.formatShort(free).split(separator: " ")
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(freeStr.first.map(String.init) ?? "0")
                        .font(.system(size: 30, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text(freeStr.dropFirst().joined(separator: " "))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 10)

                Spacer(minLength: 10)

                GeometryReader { geo in
                    let usedW = geo.size.width * min(1.0, max(0.05, Double(pct) / 100.0))
                    let purgeW = min(geo.size.width - usedW, 8.0)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.10))
                        Capsule()
                            .fill(Color.white.opacity(0.42))
                            .frame(width: usedW + purgeW)
                        Capsule()
                            .fill(Color(hex: 0x6599E8))
                            .frame(width: usedW)
                    }
                }
                .frame(height: 7)

                Spacer(minLength: 10)

                let activeIO = (state.statusSnapshot?.diskIO?.readRate ?? 0) + (state.statusSnapshot?.diskIO?.writeRate ?? 0) > 1.0
                Text(activeIO
                     ? "Read \(readRate.value) \(readRate.unit) · Write \(writeRate.value) \(writeRate.unit)"
                     : "\(ByteFormatter.formatShort(used)) used · \(pct)%")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.56))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
        }
    }

    private var networkCard: some View {
        let primary = state.statusSnapshot?.network?.first(where: { ($0.name ?? "") == "en0" })
            ?? state.statusSnapshot?.network?.first
        let rxMB = state.liveNetRxMBs > 0 ? state.liveNetRxMBs : (primary?.rxRateMBs ?? 0)
        let txMB = state.liveNetTxMBs > 0 ? state.liveNetTxMBs : (primary?.txRateMBs ?? 0)
        let rx = ByteFormatter.formatRateCompact(rxMB)
        let tx = ByteFormatter.formatRateCompact(txMB)
        let wd = state.wifiDetails
        let badge = wd.vpnActive || (state.statusSnapshot?.proxy?.enabled == true) ? "VPN" : "Wi-Fi"

        var netRows: [MetricPopoverRow] = [
            MetricPopoverRow(label: "IPv4", value: wd.ipv4 != "—" ? wd.ipv4 : (primary?.ip ?? "—"), copyableValue: wd.ipv4 != "—" ? wd.ipv4 : primary?.ip),
            MetricPopoverRow(label: "Public IP", value: wd.publicIP, copyableValue: wd.publicIP),
            MetricPopoverRow(label: "Location", value: wd.countryFlag.isEmpty ? wd.location : "\(wd.countryFlag) \(wd.location)"),
            MetricPopoverRow(label: "ISP", value: wd.isp),
            MetricPopoverRow(label: "Proxy", value: wd.proxy)
        ]
        if wd.rssi < 0 {
            netRows.append(MetricPopoverRow(label: "Signal", value: wd.signalSummary))
        }
        if wd.linkSummary != "—" {
            netRows.append(MetricPopoverRow(label: "Link", value: wd.linkSummary))
        }

        return BentoCard(fill: palette.cardFill, border: palette.cardBorder, cornerRadius: 15, padding: 15) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 5) {
                        Image(systemName: "globe")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(hex: 0x5B9EE8))
                        Text("NETWORK")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.white.opacity(0.76))
                    }
                    Spacer()
                    ClickableBadgePill(text: badge, rows: netRows)
                }

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(rx.value)
                        .font(.system(size: 30, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text(rx.unit)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 10)

                Spacer(minLength: 4)

                DualSparklineView(
                    primaryValues: state.netRxHistory.map { $0 * 1000 },
                    secondaryValues: state.netTxHistory.map { $0 * 1000 },
                    primaryColor: Color(hex: 0x54B2E5),
                    secondaryColor: Color(hex: 0x5BD99E),
                    minFloor: 35.0
                )
                .frame(height: 32)

                Spacer(minLength: 8)

                HStack {
                    Text("Upload \(tx.value) \(tx.unit)")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.56))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        state.toggleLowLag()
                        showLowLagPopover = true
                    } label: {
                        Text(state.lowLagEnabled ? "Low Lag ●" : "Low Lag")
                            .font(.system(size: 11.5, weight: state.lowLagEnabled ? .semibold : .regular))
                            .foregroundStyle(state.lowLagEnabled ? Color(hex: 0x5BE2A2) : Color.white.opacity(0.60))
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .popover(isPresented: $showLowLagPopover, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Wi-Fi Low Latency")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.white)
                            Text(state.lowLagEnabled
                                 ? "Low-latency prioritization is active for real-time calls and gaming."
                                 : "Low-latency mode is off. Click Low Lag again to enable.")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.white.opacity(0.68))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        .frame(width: 240)
                        .background(Color(hex: 0x262015))
                    }
                }
            }
        }
    }

    private var fanCard: some View {
        let smc = state.smcSnapshot
        let rpm = smc?.averageRPM ?? (state.statusSnapshot?.thermal?.fanSpeed ?? 0)
        let loadPct = smc?.loadPercent ?? (rpm > 0 ? min(100, Int(Double(rpm) / 6800.0 * 100)) : 0)

        var fanRows: [MetricPopoverRow] = []
        if let fans = smc?.fans, !fans.isEmpty {
            for f in fans {
                fanRows.append(MetricPopoverRow(
                    label: "Fan \(f.index + 1)",
                    value: "\(Int(f.rpm.rounded())) RPM"
                ))
            }
        } else {
            fanRows.append(MetricPopoverRow(label: "Fan Speed", value: "\(rpm) RPM"))
        }
        if let st = smc?.storageTemp, st > 5 {
            fanRows.append(MetricPopoverRow(label: "Storage Temperature", value: "\(Int(st.rounded()))°C"))
        }
        if let af = smc?.airflowTemp, af > 5 {
            let maxAf = max(af, state.maxAirflowTemp)
            fanRows.append(MetricPopoverRow(
                label: "Airflow Temperature",
                value: "\(Int(af.rounded()))°C",
                secondaryText: "· Max \(Int(maxAf.rounded()))°C"
            ))
        }
        if let wt = smc?.wifiTemp, wt > 5 {
            fanRows.append(MetricPopoverRow(label: "Wi-Fi Temperature", value: "\(Int(wt.rounded()))°C"))
        }

        return BentoCard(fill: palette.cardFill, border: palette.cardBorder, cornerRadius: 15, padding: 15) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 5) {
                        Image(systemName: "fanblades")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(hex: 0xC6A254))
                        Text("FAN")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.white.opacity(0.76))
                    }
                    Spacer()
                    ClickableBadgePill(text: "Speed \(loadPct)%", rows: fanRows)
                }

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: ByteFormatter.formatSpacedInt(rpm))
                        .font(.system(size: 30, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("RPM")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 10)

                Spacer(minLength: 6)

                fanPresetButtons

                Spacer(minLength: 8)

                Text(state.fanStatusText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.56))
                    .lineLimit(1)
            }
        }
    }

    private var fanPresetButtons: some View {
        HStack(spacing: 6) {
            ForEach(FanPreset.allCases) { preset in
                fanPresetPill(preset)
            }
        }
    }

    private func fanPresetPill(_ preset: FanPreset) -> some View {
        let active = state.selectedFanPreset == preset
        let fg: Color = active ? Color(hex: 0xF0E8D4) : Color.white.opacity(0.60)
        let bg: Color = active ? Color(hex: 0xC9A85B).opacity(0.24) : Color.white.opacity(0.065)
        return Button(preset.rawValue) {
            Task { await state.setFanPreset(preset) }
        }
        .buttonStyle(.plain)
        .disabled(state.isApplyingFan)
        .font(.system(size: 11.5, weight: active ? .semibold : .regular))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(fg)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Capsule().fill(bg))
        .handCursor(!state.isApplyingFan)
    }

    // MARK: - Live Sortable Processes Table

    private var processesCard: some View {
        let procs = state.sortedLiveProcesses
        let totalProcs = state.groupedProcessCount > 0 ? state.groupedProcessCount : (state.statusSnapshot?.procs ?? procs.count)

        return BentoCard(fill: palette.cardFill, border: palette.cardBorder, cornerRadius: 15, padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if state.isProcessSearchVisible {
                        HStack(spacing: 7) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.white.opacity(0.62))
                            TextField("Search apps", text: $state.processSearchText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12.5))
                                .foregroundStyle(Color.white)
                                .focused($searchFieldFocused)
                                .onExitCommand {
                                    state.processSearchText = ""
                                    state.isProcessSearchVisible = false
                                }
                            if !state.processSearchText.isEmpty {
                                Button {
                                    state.processSearchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Color.white.opacity(0.45))
                                }
                                .buttonStyle(.plain)
                                .handCursor()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        sortHeaderButton(column: .name, title: "NAME (\(totalProcs))", alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    sortHeaderButton(column: .memory, title: "MEM", alignment: .trailing)
                        .frame(width: 78, alignment: .trailing)
                    sortHeaderButton(column: .cpu, title: "% CPU", alignment: .trailing)
                        .frame(width: 112, alignment: .trailing)
                    sortHeaderButton(column: .power, title: "PWR", alignment: .trailing)
                        .frame(width: 60, alignment: .trailing)
                    sortHeaderButton(column: .pid, title: "PID", alignment: .trailing)
                        .frame(width: 64, alignment: .trailing)

                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            if state.isProcessSearchVisible {
                                state.processSearchText = ""
                                state.isProcessSearchVisible = false
                            } else {
                                state.isProcessSearchVisible = true
                                searchFieldFocused = true
                            }
                        }
                    } label: {
                        Image(systemName: state.isProcessSearchVisible ? "xmark" : "magnifyingglass")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(state.isProcessSearchVisible ? 0.72 : 0.56))
                            .frame(width: 24, height: 18)
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                Divider().overlay(Color.white.opacity(0.06))

                if procs.isEmpty {
                    Spacer()
                    if state.processSearchText.isEmpty {
                        ProgressView().tint(.white.opacity(0.6))
                    } else {
                        Text("No matching processes")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.white.opacity(0.48))
                    }
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(procs) { proc in
                                processRow(proc)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func sortHeaderButton(column: ProcessSortColumn, title: String, alignment: Alignment) -> some View {
        let active = state.processSortColumn == column
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                state.toggleProcessSort(column)
            }
        } label: {
            Text(title)
                .font(.system(size: 11, weight: active ? .bold : .semibold))
                .tracking(0.5)
                .foregroundStyle(Color.white.opacity(active ? 0.96 : 0.52))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handCursor()
    }

    private func processRow(_ proc: ProcessMetric) -> some View {
        let pid = proc.pid ?? 0
        let name = proc.name ?? "Unknown"
        let cpu = proc.cpu ?? 0
        let pwr = proc.powerImpact
        let memBytes = proc.memoryBytes ?? 0
        let isPinned = state.pinnedProcessNames.contains(name)
        let isHot = cpu >= 100.0
        let isHighPwr = (pwr ?? 0) >= 20.0
        let isWarm = !isHot && (cpu >= 30.0 || isHighPwr)
        let isHover = hoveredProcessPID == pid
        let edgeColor: Color = isHot ? Color(hex: 0xD95C57) : (isWarm ? Color(hex: 0xDFAA52) : Color.white.opacity(cpu >= 0.5 ? 0.14 : 0.06))
        let barColor: Color = isHot ? Color(hex: 0xD95C57) : (isWarm ? Color(hex: 0xCFA263) : Color.white.opacity(0.45))
        let cpuTextColor: Color = isHot ? Color(hex: 0xE56A64) : (isWarm ? Color(hex: 0xE8A84C) : Color.white.opacity(0.74))

        return HStack(spacing: 12) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(edgeColor)
                    .frame(width: 2.5, height: 15)

                Image(nsImage: state.iconForProcessRow(proc))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 19, height: 19)
                    .clipShape(RoundedRectangle(cornerRadius: 4.5))

                HStack(spacing: 6) {
                    Text(name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)

                    if let sec = proc.secondaryName, !sec.isEmpty {
                        Text(sec)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.white.opacity(0.42))
                            .lineLimit(1)
                    }

                    if isHot {
                        Image(systemName: "flame")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color(hex: 0xE56A64))
                    }

                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(AppTheme.amber.opacity(0.85))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(ByteFormatter.formatMemoryShort(memBytes))
                .font(.system(size: 12.5))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.76))
                .frame(width: 78, alignment: .trailing)

            HStack(spacing: 8) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.08))
                        if cpu >= 0.1 {
                            Capsule()
                                .fill(barColor)
                                .frame(width: geo.size.width * min(1.0, max(0.06, cpu / 100.0)))
                        }
                    }
                }
                .frame(width: 48, height: 5)

                Text(String(format: "%.1f", cpu))
                    .font(.system(size: 12.5, weight: isHot || isWarm ? .medium : .regular))
                    .monospacedDigit()
                    .foregroundStyle(cpuTextColor)
                    .frame(width: 44, alignment: .trailing)
            }
            .frame(width: 112, alignment: .trailing)

            Group {
                if let p = pwr {
                    Text(String(format: "%.1f", p))
                        .foregroundStyle(isHighPwr ? Color(hex: 0xE8A84C) : Color.white.opacity(0.68))
                } else {
                    Text("--")
                        .foregroundStyle(Color.white.opacity(0.38))
                }
            }
            .font(.system(size: 12.5, weight: isHighPwr ? .medium : .regular))
            .monospacedDigit()
            .frame(width: 60, alignment: .trailing)

            Text(verbatim: "\(pid)")
                .font(.system(size: 12.5))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.56))
                .frame(width: 64, alignment: .trailing)

            Button {
                openMenuPID = (openMenuPID == pid) ? nil : pid
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(isHover || openMenuPID == pid ? 0.85 : 0.44))
                    .frame(width: 24, height: 20)
            }
            .buttonStyle(.plain)
            .handCursor()
            .popover(isPresented: Binding(
                get: { openMenuPID == pid },
                set: { if !$0 { openMenuPID = nil } }
            ), arrowEdge: .bottom) {
                processActionPopover(proc: proc, pid: pid, name: name, isPinned: isPinned)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6.5)
        .background(Color.white.opacity(isHover ? 0.045 : 0.0))
        .contentShape(Rectangle())
        .onTapGesture {
            state.openProcessInspector(for: proc)
        }
        .onHover { hovering in
            hoveredProcessPID = hovering ? pid : (hoveredProcessPID == pid ? nil : hoveredProcessPID)
        }
    }

    private func processActionPopover(proc: ProcessMetric, pid: Int, name: String, isPinned: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            popoverMenuItem(icon: isPinned ? "pin.slash" : "pin", title: isPinned ? "Unpin Row" : "Pin Row") {
                openMenuPID = nil
                state.togglePinProcess(name)
            }
            popoverMenuItem(icon: "lightbulb", title: "Why is this running?") {
                openMenuPID = nil
                state.openProcessInspector(for: proc)
            }
            popoverMenuItem(icon: "folder", title: "Reveal in Finder") {
                openMenuPID = nil
                state.revealProcessInFinder(pid: pid)
            }

            Divider().overlay(Color.white.opacity(0.08)).padding(.vertical, 4)

            popoverMenuItem(icon: "doc.on.doc", title: "Copy Process Name") {
                openMenuPID = nil
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(name, forType: .string)
            }
            popoverMenuItem(icon: "doc.on.doc", title: "Copy PID") {
                openMenuPID = nil
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(pid)", forType: .string)
            }

            Divider().overlay(Color.white.opacity(0.08)).padding(.vertical, 4)

            popoverMenuItem(icon: "rectangle.portrait.and.arrow.right", title: "Terminate") {
                openMenuPID = nil
                state.terminateProcess(pid: pid, force: false)
            }
            popoverMenuItem(icon: "xmark.circle", title: "Force Quit", isDestructive: true) {
                openMenuPID = nil
                state.terminateProcess(pid: pid, force: true)
            }
        }
        .padding(8)
        .frame(width: 196)
        .background(Color(hex: 0x262218))
    }

    private func popoverMenuItem(icon: String, title: String, isDestructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Spacer()
            }
            .foregroundStyle(isDestructive ? Color(hex: 0xF38B82) : Color.white.opacity(0.88))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handCursor()
    }

    private func estimatedCPUPower(usage: Double) -> Double {
        if let raw = state.smcSnapshot?.cpuPower, raw > 0.05 {
            return raw * min(1.0, max(0.15, usage / 60.0))
        }
        return max(0.4, usage * 0.14 + 0.3)
    }

    private func estimatedGPUPower(usage: Double) -> Double {
        return max(0.1, usage * 0.065)
    }

    private func formatUptimeLong(seconds: Int64?, fallback: String) -> String {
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
