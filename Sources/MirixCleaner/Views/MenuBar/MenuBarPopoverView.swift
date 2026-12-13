import SwiftUI
import AppKit

/// Pixel-exact 1-to-1 Menu Bar Popover matching Mole's popover layout, typography, colors, spacing & interactions.
struct MenuBarPopoverView: View {
    @Bindable var state: AppState
    let onOpenMainWindow: () -> Void

    private let cardFill = Color(hex: 0x241F14).opacity(0.76)
    private let cardBorder = Color.white.opacity(0.075)

    var body: some View {
        let s = state.statusSnapshot
        let score = s?.healthScore ?? 94
        let label = score >= 90 ? "Excellent" : (score >= 75 ? "Good" : "Fair")
        let chip = (s?.hardware?.cpuModel ?? "Apple Silicon").replacingOccurrences(of: "Apple ", with: "")
        let ram = (s?.hardware?.totalRAM ?? "36 GB").replacingOccurrences(of: ".0 ", with: " ")
        let osFull = s?.hardware?.osVersion ?? "macOS"
        let uptimeText = formatLongUptime(seconds: s?.uptimeSeconds, fallback: s?.uptime ?? "—")

        VStack(alignment: .leading, spacing: 10) {
            // Top Health Header (clickable -> opens Status in main window)
            VStack(alignment: .leading, spacing: 9) {
                Button {
                    state.selectedTab = .status
                    onOpenMainWindow()
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "sun.max.fill")
                            .font(.system(size: 19))
                            .foregroundStyle(Color(hex: 0x55D394))
                            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 2 }
                        Text("\(score)")
                            .font(.system(size: 28, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                        Text(label)
                            .font(.system(size: 15, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.80))
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .handCursor()

                HStack(spacing: 6) {
                    headerPill(chip)
                    headerPill(ram)
                    headerPill(osFull)
                    headerPill("up \(uptimeText)")
                }
            }

            // 2x3 Mini Bento Grid
            HStack(spacing: 9) {
                miniCPUCard
                miniGPUCard
            }
            .frame(height: 112)

            HStack(spacing: 9) {
                miniMemCard
                miniDiskCard
            }
            .frame(height: 108)

            HStack(spacing: 9) {
                miniNetCard
                miniFanCard
            }
            .frame(height: 114)

            // Full-width Battery Card with all 3 live rings (MacBook, AirPods Case, AirPods)
            miniBatteryCard

            // Top 5 Processes with interactive Memory / % CPU sort toggle
            miniProcessesCard

            // Unified Bottom Tools + Clean History Card
            bottomToolsAndHistoryCard

            // Bottom Action Row
            Button {
                onOpenMainWindow()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 13))
                    Text("Open Mirix Cleaner")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Color(hex: 0x55D497))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .handCursor()
        }
        .padding(14)
        .frame(width: 364)
        .background(
            LinearGradient(
                colors: [Color(hex: 0x352E1A), Color(hex: 0x1B1914)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private func headerPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(0.76))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(Color.white.opacity(0.075))
            )
    }

    private func cardBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(Color.white.opacity(0.76))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(Color.white.opacity(0.075))
            )
    }

    // MARK: - 2x3 Cards

    private var miniCPUCard: some View {
        let cpu = state.statusSnapshot?.cpu
        let usage = Int((cpu?.usage ?? 0).rounded())
        let cores = cpu?.perCore ?? Array(repeating: 4.0, count: 14)
        let eCores = cpu?.eCoreCount ?? 4
        let smcTemp = state.smcSnapshot?.cpuTemp ?? 0
        let cpuW = max(0.4, Double(usage) * 0.14 + 0.3)

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11.5, padding: 11) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 4.5) {
                        Image(systemName: "cpu")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0x5BC489))
                        Text("CPU")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                    }
                    Spacer()
                    cardBadge(smcTemp > 0 ? "\(Int(smcTemp.rounded()))°C" : "\(cpu?.coreCount ?? 0)C")
                }

                HStack(alignment: .firstTextBaseline, spacing: 2.5) {
                    Text("\(usage)")
                        .font(.system(size: 23, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("%")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 5)

                Spacer(minLength: 4)

                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(Array(cores.prefix(14).enumerated()), id: \.offset) { idx, v in
                        let h = v < 4 ? 1.2 : max(2.2, 16.0 * min(1.0, v / 100.0))
                        RoundedRectangle(cornerRadius: 1)
                            .fill(idx < eCores ? Color(hex: 0x5592E2) : Color(hex: 0x4DCB86))
                            .frame(maxWidth: .infinity)
                            .frame(height: h)
                    }
                }
                .frame(height: 16, alignment: .bottom)

                Spacer(minLength: 6)

                Text("\(usage < 25 ? "idle" : (usage <= 65 ? "normal" : "high")) · \(String(format: "%.1fW", cpuW))")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.56))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var miniGPUCard: some View {
        let gpu = state.statusSnapshot?.gpu?.first
        let liveGPU = state.gpuHistory.last ?? 0
        let usage = Int(liveGPU.rounded())
        let smcTemp = state.smcSnapshot?.gpuTemp ?? 0
        let gpuW = max(0.1, liveGPU * 0.065)

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11.5, padding: 11) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 4.5) {
                        GPUCardIcon(color: Color(hex: 0xDE9C4B), size: 11)
                        Text("GPU")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                    }
                    Spacer()
                    cardBadge(smcTemp > 0 ? "\(Int(smcTemp.rounded()))°C" : "\(gpu?.coreCount ?? 0)C")
                }

                HStack(alignment: .firstTextBaseline, spacing: 2.5) {
                    Text("\(usage)")
                        .font(.system(size: 23, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("%")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 5)

                Spacer(minLength: 4)

                SparklineView(values: state.gpuHistory, color: Color(hex: 0xD89A4E), fillGradient: true, minMaxFixed: 0...100)
                    .frame(height: 18)

                Spacer(minLength: 6)

                Text("\(usage < 15 ? "idle" : (usage <= 65 ? "normal" : "high")) · \(String(format: "%.1fW", gpuW))")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.56))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var miniMemCard: some View {
        let mem = state.statusSnapshot?.memory
        let mb = state.memoryBreakdown
        let pct = Int((mb.totalBytes > 0 ? mb.usedPercent : (mem?.usedPercent ?? 0)).rounded())
        let usedBytes = mb.usedBytes > 0 ? mb.usedBytes : (mem?.used ?? 0)
        let totalBytes = mb.totalBytes > 0 ? mb.totalBytes : (mem?.total ?? 0)
        let pressureLabel = (mb.totalBytes > 0 ? mb.pressureLabel : (mem?.pressure ?? "normal")).capitalized

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11.5, padding: 11) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 4.5) {
                        Image(systemName: "memorychip")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0xE2C15B))
                        Text("MEM")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                    }
                    Spacer()
                    cardBadge(pressureLabel)
                }

                HStack(alignment: .firstTextBaseline, spacing: 2.5) {
                    Text("\(pct)")
                        .font(.system(size: 23, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("%")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 5)

                Spacer(minLength: 4)

                SparklineView(values: state.memHistory, color: Color(hex: 0xE0C060), fillGradient: true, minMaxFixed: 0...100)
                    .frame(height: 18)

                Spacer(minLength: 6)

                Text("\(ByteFormatter.formatMemoryShort(usedBytes)) / \(ByteFormatter.formatMemoryShort(totalBytes))")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.56))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var miniDiskCard: some View {
        let disk = state.statusSnapshot?.disks?.first
        let total = disk?.total ?? state.analyzeDiskTotal
        let used = disk?.used ?? state.analyzeDiskUsed
        let free = max(0, total - used)
        let pct = Int((disk?.usedPercent ?? 0).rounded())
        let freeParts = ByteFormatter.formatShort(free).split(separator: " ")

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11.5, padding: 11) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 4.5) {
                        Image(systemName: "cylinder.split.1x2")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0x6F9FE5))
                        Text("Free space")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                    }
                    Spacer()
                    cardBadge(ByteFormatter.formatShort(total))
                }

                HStack(alignment: .firstTextBaseline, spacing: 3.5) {
                    Text(freeParts.first.map(String.init) ?? "0")
                        .font(.system(size: 23, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text(freeParts.dropFirst().joined(separator: " "))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 5)

                Spacer(minLength: 6)

                GeometryReader { geo in
                    let usedW = geo.size.width * min(1, max(0.05, Double(pct) / 100.0))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.09))
                        Capsule()
                            .fill(Color(hex: 0x5C98E8))
                            .frame(width: usedW)
                    }
                }
                .frame(height: 6.5)

                Spacer(minLength: 6)

                Text("\(ByteFormatter.formatShort(used)) used · \(pct)%")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.56))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var miniNetCard: some View {
        let net = state.statusSnapshot?.network?.first(where: { ($0.name ?? "") == "en0" }) ?? state.statusSnapshot?.network?.first
        let rxMB = state.liveNetRxMBs > 0 ? state.liveNetRxMBs : (net?.rxRateMBs ?? 0)
        let txMB = state.liveNetTxMBs > 0 ? state.liveNetTxMBs : (net?.txRateMBs ?? 0)
        let rxTuple = ByteFormatter.formatRateCompact(rxMB)
        let txTuple = ByteFormatter.formatRateCompact(txMB)
        let badge = state.wifiDetails.vpnActive || (state.statusSnapshot?.proxy?.enabled == true) ? "VPN" : "Wi-Fi"

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11.5, padding: 11) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 4.5) {
                        Image(systemName: "globe")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0x5B9EE8))
                        Text("Network")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                    }
                    Spacer()
                    cardBadge(badge)
                }

                HStack(alignment: .firstTextBaseline, spacing: 3.5) {
                    Text(rxTuple.value)
                        .font(.system(size: 23, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text(rxTuple.unit)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 5)

                Spacer(minLength: 4)

                DualSparklineView(
                    primaryValues: state.netRxHistory.map { $0 * 1000 },
                    secondaryValues: state.netTxHistory.map { $0 * 1000 },
                    primaryColor: Color(hex: 0x54B2E5),
                    secondaryColor: Color(hex: 0x5BD99E),
                    minFloor: 35.0
                )
                .frame(height: 19)

                Spacer(minLength: 6)

                HStack {
                    Text("Upload \(txTuple.value) \(txTuple.unit)")
                        .foregroundStyle(Color.white.opacity(0.56))
                    Spacer(minLength: 4)
                    Button {
                        state.toggleLowLag()
                    } label: {
                        Text("Low Lag")
                            .fontWeight(.medium)
                            .foregroundStyle(state.lowLagEnabled ? Color(hex: 0x5BE2A2) : Color.white.opacity(0.78))
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }
                .font(.system(size: 11))
                .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var miniFanCard: some View {
        let smc = state.smcSnapshot
        let rpm = smc?.averageRPM ?? (state.statusSnapshot?.thermal?.fanSpeed ?? 0)
        let loadPct = smc?.loadPercent ?? 0

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11.5, padding: 11) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 4.5) {
                        Image(systemName: "fanblades")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0xC6A254))
                        Text("Fan")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                    }
                    Spacer()
                    cardBadge("Speed \(loadPct)%")
                }

                HStack(alignment: .firstTextBaseline, spacing: 3.5) {
                    Text(verbatim: ByteFormatter.formatSpacedInt(rpm))
                        .font(.system(size: 23, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("RPM")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 4)

                Text(state.fanStatusText)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.56))
                    .lineLimit(1)
                    .padding(.top, 2)

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    ForEach(FanPreset.allCases) { p in
                        let active = state.selectedFanPreset == p
                        Button(p.rawValue) {
                            Task { await state.setFanPreset(p) }
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isApplyingFan)
                        .font(.system(size: 11, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? Color(hex: 0xF0E8D4) : Color.white.opacity(0.62))
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(active ? Color(hex: 0xC9A85B).opacity(0.24) : Color.white.opacity(0.065))
                        )
                        .handCursor(!state.isApplyingFan)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Battery Card (3 Live Rings)

    private var miniBatteryCard: some View {
        let bat = state.statusSnapshot?.batteries?.first
        let smart = state.batteryTelemetry
        let pct = Int((smart.currentPercent > 0 ? smart.currentPercent : (bat?.percent ?? 100)).rounded())
        let cycles = smart.cycleCount > 0 ? smart.cycleCount : (bat?.cycleCount ?? 0)
        let ratedWatts = state.adapterWatts > 0 ? state.adapterWatts : smart.adapterRatedWatts
        let statusLine = state.isPluggedIn
            ? ((smart.fullyCharged || pct >= 100) ? "Charged" : "Charging")
            : "On Battery"

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11.5, padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "battery.100")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: 0x5BC489))
                    Text("Battery")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.82))
                    Text("\(cycles) cycles")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.white.opacity(0.56))
                    Spacer()
                    cardBadge("\(bat?.capacity ?? 100)% Health")
                }

                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text("\(pct)%")
                                .font(.system(size: 25, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(Color.white)
                            if state.isPluggedIn && ratedWatts > 0 {
                                HStack(spacing: 2) {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 11))
                                    Text("\(ratedWatts)W")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .monospacedDigit()
                                }
                                .foregroundStyle(Color.white.opacity(0.76))
                            }
                        }
                        Text(statusLine)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.white.opacity(0.58))
                    }

                    Spacer()

                    HStack(spacing: 7) {
                        miniDeviceRing(symbol: "laptopcomputer", fraction: Double(pct) / 100.0, showBolt: false, tip: "MacBook · \(pct)%")
                        ForEach(state.batteryAccessories) { acc in
                            miniDeviceRing(
                                symbol: acc.symbol,
                                fraction: Double(acc.percent) / 100.0,
                                showBolt: acc.isCharging,
                                tip: "\(acc.name) · \(acc.percent)%"
                            )
                        }
                    }
                }
            }
        }
    }

    private func miniDeviceRing(symbol: String, fraction: Double, showBolt: Bool, tip: String) -> some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.14), lineWidth: 2.7)
            Circle()
                .trim(from: 0, to: min(1.0, max(0.08, fraction)))
                .stroke(Color(hex: 0x58C48B), style: StrokeStyle(lineWidth: 2.7, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.86))
            if showBolt {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color(hex: 0x5BE2A2))
                    .offset(y: -16)
            }
        }
        .frame(width: 33, height: 33)
        .help(tip)
    }

    // MARK: - Top Processes Card (toggleable Memory / % CPU sort)

    private var miniProcessesCard: some View {
        let source = state.liveProcesses.isEmpty ? (state.statusSnapshot?.topProcesses ?? []) : state.liveProcesses
        let sorted = state.menuBarSortByCPU
            ? source.sorted { ($0.cpu ?? 0) > ($1.cpu ?? 0) }
            : source.sorted { ($0.memoryBytes ?? 0) > ($1.memoryBytes ?? 0) }
        let procs = Array(sorted.prefix(5))

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11.5, padding: 13) {
            VStack(spacing: 9.5) {
                HStack {
                    Text("Top Processes")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.58))
                    Spacer()
                    Button {
                        state.menuBarSortByCPU = false
                    } label: {
                        Text("Memory")
                            .font(.system(size: 11.5, weight: !state.menuBarSortByCPU ? .semibold : .regular))
                            .foregroundStyle(Color.white.opacity(!state.menuBarSortByCPU ? 0.95 : 0.50))
                            .frame(width: 70, alignment: .trailing)
                    }
                    .buttonStyle(.plain)
                    .handCursor()

                    Button {
                        state.menuBarSortByCPU = true
                    } label: {
                        Text("% CPU")
                            .font(.system(size: 11.5, weight: state.menuBarSortByCPU ? .semibold : .regular))
                            .foregroundStyle(Color.white.opacity(state.menuBarSortByCPU ? 0.95 : 0.50))
                            .frame(width: 50, alignment: .trailing)
                    }
                    .buttonStyle(.plain)
                    .handCursor()

                    Color.clear.frame(width: 18, height: 10)
                }

                ForEach(procs) { p in
                    let cpu = p.cpu ?? 0
                    let pid = p.pid ?? 0
                    HStack {
                        Text(p.name ?? "Unknown")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .lineLimit(1)
                        Spacer()
                        Text(ByteFormatter.formatMemory(p.memoryBytes ?? 0))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.72))
                            .frame(width: 70, alignment: .trailing)
                        Text(String(format: "%.1f", cpu))
                            .font(.system(size: 12, weight: cpu >= 50 ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(cpu >= 50 ? Color(hex: 0xE5A24C) : Color.white.opacity(0.74))
                            .frame(width: 50, alignment: .trailing)
                        Menu {
                            Button("Reveal in Finder") { state.revealProcessInFinder(pid: pid) }
                            Button("Copy PID (\(pid))") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("\(pid)", forType: .string)
                            }
                            Divider()
                            Button("Terminate") { state.terminateProcess(pid: pid, force: false) }
                            Button("Force Quit", role: .destructive) { state.terminateProcess(pid: pid, force: true) }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.46))
                                .frame(width: 18, height: 14)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(width: 18)
                        .handCursor()
                    }
                }
            }
        }
    }

    // MARK: - Unified Bottom Tools & Clean History Card

    private var bottomToolsAndHistoryCard: some View {
        BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11.5, padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    HStack(spacing: 11) {
                        Image(systemName: "camera")
                        Image(systemName: state.isMicrophoneInUse ? "mic.fill" : "mic")
                            .foregroundStyle(state.isMicrophoneInUse ? AppTheme.amber : Color.white.opacity(0.50))
                    }
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.white.opacity(0.50))

                    Spacer()

                    Button {
                        state.toggleKeepAwake()
                    } label: {
                        HStack(spacing: 5.5) {
                            Image(systemName: "cup.and.saucer")
                                .font(.system(size: 12.5))
                            Text("Awake")
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(state.keepScreenAwake ? AppTheme.amber : Color.white.opacity(0.80))
                    }
                    .buttonStyle(.plain)
                    .handCursor()

                    Button {
                        state.triggerCleanScreen()
                    } label: {
                        HStack(spacing: 5.5) {
                            Image(systemName: "paintbrush")
                                .font(.system(size: 12.5))
                            Text("Screen")
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.80))
                    }
                    .buttonStyle(.plain)
                    .handCursor()

                    Button {
                        state.ejectExternalVolumes()
                    } label: {
                        Image(systemName: "eject")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.white.opacity(0.52))
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .help("Eject external volumes")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                Divider().overlay(Color.white.opacity(0.06))

                HStack {
                    historyColumn(
                        value: state.historyStats.totalCleanedBytes == 0 ? "0 KB" : ByteFormatter.formatShort(state.historyStats.totalCleanedBytes),
                        label: "Cleaned"
                    )
                    Spacer()
                    historyColumn(
                        value: "\(state.historyStats.uninstalledCount)",
                        label: "Uninstalled"
                    )
                    Spacer()
                    historyColumn(
                        value: "\(state.historyStats.optimizedCount)",
                        label: "Optimized"
                    )
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
            }
        }
    }

    private func historyColumn(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 17, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Color.white)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.52))
        }
        .frame(minWidth: 78)
    }

    private func formatLongUptime(seconds: Int64?, fallback: String) -> String {
        guard let sec = seconds, sec > 0 else { return fallback }
        let days = sec / 86400
        let hrs = (sec % 86400) / 3600
        if days > 0 {
            let dWord = days == 1 ? "day" : "days"
            let hWord = hrs == 1 ? "hr" : "hrs"
            return "\(days) \(dWord), \(hrs) \(hWord)"
        }
        let mins = (sec % 3600) / 60
        return hrs > 0 ? "\(hrs) hrs, \(mins) mins" : "\(mins) mins"
    }
}
