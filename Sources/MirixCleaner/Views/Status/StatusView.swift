import SwiftUI
import AppKit

struct StatusView: View {
    @Bindable var state: AppState

    private var palette: PlanetPalette { AppTheme.palette(for: .status) }

    var body: some View {
        GeometryReader { geo in
            let rowSpacing: CGFloat = 12
            let contentWidth = max(600, geo.size.width - 48)
            let usable = contentWidth - rowSpacing * 3
            let wideCol = usable * 0.312
            let narrowCol = usable * 0.2293

            VStack(spacing: 12) {
                // Top 8 live telemetry cards isolated from the processes table so 1s metric ticks
                // never invalidate or diff the scrollable process list.
                StatusTelemetryGrid(
                    state: state,
                    palette: palette,
                    wideCol: wideCol,
                    narrowCol: narrowCol,
                    rowSpacing: rowSpacing
                )

                // Bottom Sortable Processes Table
                StatusProcessesCard(state: state, palette: palette)
                    .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 18)
        }
    }
}

private struct StatusTelemetryGrid: View {
    @Bindable var state: AppState
    let palette: PlanetPalette
    let wideCol: CGFloat
    let narrowCol: CGFloat
    let rowSpacing: CGFloat

    @State private var showLowLagPopover: Bool = false

    var body: some View {
        let isCompactWide = wideCol < 275
        let isCompactNarrow = narrowCol < 210

        VStack(spacing: 12) {
            // Row 1: HEALTH + CPU + GPU + MEMORY
            HStack(spacing: rowSpacing) {
                healthCard
                    .frame(width: wideCol, height: 170)
                cpuCard
                    .frame(width: narrowCol, height: 170)
                gpuCard
                    .frame(width: narrowCol, height: 170)
                memoryCard(isCompactWidth: isCompactNarrow)
                    .frame(width: narrowCol, height: 170)
            }

            // Row 2: BATTERY + FREE SPACE + NETWORK + FAN
            HStack(spacing: rowSpacing) {
                batteryCard(isCompactWidth: isCompactWide)
                    .frame(width: wideCol, height: 170)
                diskCard(isCompactWidth: isCompactNarrow)
                    .frame(width: narrowCol, height: 170)
                networkCard
                    .frame(width: narrowCol, height: 170)
                fanCard
                    .frame(width: narrowCol, height: 170)
            }
        }
    }

    // MARK: - Row 1 Cards

    private var healthCard: some View {
        let s = state.statusSnapshot
        let score = s?.healthScore ?? 94
        let label = score >= 85 ? "Excellent" : (score >= 65 ? "Good" : (score >= 45 ? "Fair" : "Needs Attention"))
        let fullChip = s?.hardware?.cpuModel ?? "Apple Silicon"
        let chip = fullChip.replacingOccurrences(of: "Apple ", with: "")
        let uptimeNice = state.formatStatusUptimeLong(seconds: s?.uptimeSeconds, fallback: s?.uptime ?? "—")
        let penalty = max(0, 100 - score)
        let uptimeSec = s?.uptimeSeconds ?? 0
        let uptimePenalty = uptimeSec > 1_209_600 ? 3 : (uptimeSec > 604_800 ? 1 : 0)
        let subMessage: String = {
            let msg = s?.healthScoreMsg ?? "System running smoothly"
            let hasNonUptimeIssue = msg.contains(":") && !msg.hasSuffix(": Restart Recommended")
            if uptimePenalty > 0 && penalty > 0 && penalty <= uptimePenalty && !hasNonUptimeIssue {
                let unit = penalty == 1 ? "pt" : "pts"
                return "Long time since restart, -\(penalty) \(unit)"
            }
            return msg
        }()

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
                    ClickableBadgePill(text: chip, rows: state.hardwarePopoverRows())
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
        let cores = cpu?.perCore ?? Array(repeating: 4.0, count: 14)
        let eCores = cpu?.eCoreCount ?? 4
        let coreCount = cpu?.coreCount ?? cores.count
        let cpuW = state.estimatedCPUPowerWatts(usage: Double(usage))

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
                    ClickableBadgePill(text: temp > 0 ? "\(Int(temp.rounded()))°C" : "\(coreCount)C", rows: state.cpuPopoverRows())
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
        let cores = gpu?.coreCount ?? 0
        let gpuW = state.estimatedGPUPowerWatts(usage: liveGPU)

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
                    ClickableBadgePill(text: temp > 0 ? "\(Int(temp.rounded()))°C" : "\(cores)C", rows: state.gpuPopoverRows())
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

    private func memoryCard(isCompactWidth: Bool) -> some View {
        let mem = state.statusSnapshot?.memory
        let mb = state.memoryBreakdown
        let pct = Int((mb.totalBytes > 0 ? mb.usedPercent : (mem?.usedPercent ?? 0)).rounded())
        let usedBytes = mb.usedBytes > 0 ? mb.usedBytes : (mem?.used ?? 0)
        let usedStr = ByteFormatter.formatMemory(usedBytes)
        let swapStr = ByteFormatter.formatMemory(mem?.swapUsed ?? 0)
        let pressure = mb.totalBytes > 0 ? mb.pressureLabel : (mem?.pressure ?? "normal").lowercased()
        let pressureBadge = isCompactWidth ? pressure.capitalized : "Pressure \(pressure)"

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
                    ClickableBadgePill(text: pressureBadge, rows: state.memoryPopoverRows(), compact: isCompactWidth)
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

    private func batteryCard(isCompactWidth: Bool) -> some View {
        let bat = state.statusSnapshot?.batteries?.first
        let smart = state.batteryTelemetry
        let hasInternalBattery = smart.hasInternalBattery || !(state.statusSnapshot?.batteries?.isEmpty ?? true)
        let pct = Int((smart.currentPercent > 0 ? smart.currentPercent : (bat?.percent ?? 100)).rounded())
        let isPlugged = hasInternalBattery ? state.isPluggedIn : true
        let ratedWatts = state.adapterWatts > 0 ? state.adapterWatts : smart.adapterRatedWatts
        let cap = bat?.capacity ?? (smart.designCapacityMAh > 0 ? Int((Double(smart.fullChargeCapacityMAh) / Double(smart.designCapacityMAh) * 100.0).rounded()) : 100)
        let cycles = smart.cycleCount > 0 ? smart.cycleCount : (bat?.cycleCount ?? 0)
        let liveSMC = state.smcSnapshot?.systemPower ?? 0
        let sysW = liveSMC > 0.5 ? liveSMC : smart.systemPowerW
        let batW = smart.batteryPowerW > 0.01 ? smart.batteryPowerW : abs(state.statusSnapshot?.thermal?.batteryPower ?? 0)
        let inputW: Double = isPlugged ? (smart.inputPowerW > 0.1 ? smart.inputPowerW : (sysW + (smart.isCharging ? batW : 0))) : 0
        let macStatusLabel: String = {
            if smart.isCharging { return "Charging" }
            if isPlugged { return (smart.fullyCharged || pct >= 100) ? "Charged" : "Not Charging" }
            return "On Battery"
        }()
        let formattedMinutes: String? = {
            guard smart.timeRemainingMinutes > 0 else { return nil }
            let h = smart.timeRemainingMinutes / 60
            let m = smart.timeRemainingMinutes % 60
            return h > 0 ? (m > 0 ? "\(h)h \(m)m" : "\(h)h") : "\(m)m"
        }()
        let timeHint = formattedMinutes.map { " · \($0) to full" } ?? ""
        let timeLeft = formattedMinutes ?? bat?.timeLeft.flatMap { $0.isEmpty ? nil : $0 }
        let ringSpacing: CGFloat = isCompactWidth ? 4 : 6
        let ringSize: CGFloat = isCompactWidth ? 27 : 31

        let footerText: String = {
            if !hasInternalBattery {
                return sysW > 0.5 ? "Connected to AC power · \(String(format: "%.1fW", sysW))" : "Connected to AC power"
            }
            if isPlugged {
                if smart.isCharging && batW > 0.2 {
                    return "\(String(format: "%.0fW", inputW)) from the adapter, \(String(format: "%.1fW", batW)) of it charging the battery"
                } else if smart.isCharging {
                    return "\(String(format: "%.0fW", inputW)) from the adapter, charging\(timeHint)"
                } else if smart.fullyCharged || pct >= 100 {
                    return "\(String(format: "%.0fW", inputW)) from the adapter, battery full"
                } else {
                    return "\(String(format: "%.0fW", inputW)) from the adapter, not charging"
                }
            }
            return "On battery · \(String(format: "%.1fW", sysW > 0.5 ? sysW : batW))\(timeLeft.map { " · \($0) left" } ?? "")"
        }()

        return BentoCard(fill: palette.cardFill, border: palette.cardBorder, cornerRadius: 15, padding: 15) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: hasInternalBattery ? "battery.100" : "powerplug")
                            .font(.system(size: 12))
                            .foregroundStyle(Color(hex: 0x5BC489))
                        Text(hasInternalBattery ? "BATTERY" : "POWER")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(Color.white.opacity(0.82))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if hasInternalBattery {
                        Text("\(cycles) cycles")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.58))
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                    }
                    Spacer(minLength: 2)
                    if hasInternalBattery {
                        ClickableBadgePill(text: "\(cap)% Health", rows: state.batteryPopoverRows(), compact: isCompactWidth)
                    }
                }

                HStack(alignment: .center, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        if hasInternalBattery {
                            Text("\(pct)")
                                .font(.system(size: 30, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(Color.white)
                            Text("%")
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.60))
                        } else {
                            Text("AC Power")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(Color.white)
                        }
                        if ratedWatts > 0 && isPlugged {
                            HStack(spacing: 2) {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 11))
                                Text("\(ratedWatts)W")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Color.white.opacity(0.76))
                            .padding(.leading, isCompactWidth ? 2 : 4)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.76)

                    Spacer(minLength: 2)

                    if hasInternalBattery || !state.batteryAccessories.isEmpty {
                        HStack(spacing: ringSpacing) {
                            if hasInternalBattery {
                                deviceRing(symbol: "laptopcomputer", fraction: Double(pct) / 100.0, showBolt: smart.isCharging, size: ringSize, tip: "MacBook · \(pct)% · \(macStatusLabel)")
                            }
                            ForEach(state.batteryAccessories) { acc in
                                deviceRing(
                                    symbol: acc.symbol,
                                    fraction: Double(acc.percent) / 100.0,
                                    showBolt: acc.isCharging,
                                    size: ringSize,
                                    tip: "\(acc.name) · \(acc.percent)%\(acc.isCharging ? " · Charging" : "")"
                                )
                            }
                        }
                        .layoutPriority(1)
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
                    .minimumScaleFactor(0.76)
                    .truncationMode(.tail)
            }
        }
    }

    private func deviceRing(symbol: String, fraction: Double, showBolt: Bool, size: CGFloat, tip: String) -> some View {
        let isCompact = size < 30
        return ZStack {
            Circle()
                .stroke(Color.white.opacity(0.14), lineWidth: isCompact ? 2.2 : 2.5)
            Circle()
                .trim(from: 0, to: min(1.0, max(0.08, fraction)))
                .stroke(Color(hex: 0x5BC489), style: StrokeStyle(lineWidth: isCompact ? 2.2 : 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: symbol)
                .font(.system(size: isCompact ? 10.5 : 11.5))
                .foregroundStyle(Color.white.opacity(0.84))
            if showBolt {
                Image(systemName: "bolt.fill")
                    .font(.system(size: isCompact ? 7.5 : 8.5, weight: .bold))
                    .foregroundStyle(Color(hex: 0x5BE2A2))
                    .offset(y: isCompact ? -13 : -15)
            }
        }
        .frame(width: size, height: size)
        .help(tip)
    }

    private func diskCard(isCompactWidth: Bool) -> some View {
        let disk = state.statusSnapshot?.disks?.first
        let total = disk?.total ?? state.analyzeDiskTotal
        let used = disk?.used ?? state.analyzeDiskUsed
        let free = max(0, total - used)
        let pct = Int((disk?.usedPercent ?? (total > 0 ? Double(used) / Double(total) * 100 : 0)).rounded())
        let readRate = ByteFormatter.formatRateCompact(state.statusSnapshot?.diskIO?.readRate ?? 0)
        let writeRate = ByteFormatter.formatRateCompact(state.statusSnapshot?.diskIO?.writeRate ?? 0)
        let isCleaningActive: Bool = {
            if case .cleaning = state.cleanPhase { return true }
            return false
        }()
        let trashAction: MetricPopoverAction? = (state.statusSnapshot?.trashSize ?? 0) > 0 || state.isEmptyingTrash
            ? MetricPopoverAction(
                title: "Empty Trash",
                busyTitle: state.isEmptyingTrash ? "Emptying Trash..." : "Cleaning in progress...",
                icon: "trash",
                isDestructive: true,
                isBusy: state.isEmptyingTrash || isCleaningActive,
                confirmationTitle: "Empty Trash?",
                confirmLabel: "Empty"
            ) {
                Task { await state.emptyTrashNow() }
            }
            : nil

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
                    ClickableBadgePill(text: ByteFormatter.formatShort(total), rows: state.diskPopoverRows(), compact: isCompactWidth, action: trashAction)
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
                    ClickableBadgePill(text: badge, rows: state.networkPopoverRows())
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
                    ClickableBadgePill(text: "Speed \(loadPct)%", rows: state.fanPopoverRows())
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
}

// MARK: - Live Sortable Processes Table

private struct StatusProcessesCard: View {
    @Bindable var state: AppState
    let palette: PlanetPalette
    @FocusState private var searchFieldFocused: Bool

    var body: some View {
        let procs = state.sortedLiveProcesses
        let totalProcs = state.groupedProcessCount > 0 ? state.groupedProcessCount : procs.count

        BentoCard(fill: palette.cardFill, border: palette.cardBorder, cornerRadius: 15, padding: 0) {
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
                    ProcessTableView(
                        processes: procs,
                        pinnedNames: state.pinnedProcessNames,
                        interactionRevision: state.processListInteractionRevision,
                        iconProvider: { proc in state.iconForProcessRow(proc) },
                        onInspect: { proc in state.openProcessInspector(for: proc) },
                        onTogglePin: { name in state.togglePinProcess(name) },
                        onRevealInFinder: { pid in state.revealProcessInFinder(pid: pid) },
                        onTerminate: { pid, force in state.terminateProcess(pid: pid, force: force) }
                    )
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
}
