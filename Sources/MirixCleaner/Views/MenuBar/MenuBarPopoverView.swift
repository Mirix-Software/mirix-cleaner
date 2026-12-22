import SwiftUI
import AppKit

/// Pixel-exact 1-to-1 Menu Bar Popover matching Mole's measured dimensions (340x836pt),
/// warm-amber glass palette, card heights (109.5/88.5/174.5/91pt), 8.5pt gaps, and bottom popovers.
struct MenuBarPopoverView: View {
    @Bindable var state: AppState
    let onOpenMainWindow: () -> Void
    @State private var showLowLagPopover: Bool = false

    // Exact measured warm-glass surface (cards slightly lighter than backdrop, matching Mole pixel-for-pixel)
    private let cardFill = Color.white.opacity(0.036)
    private let cardBorder = Color.white.opacity(0.065)
    private let cardBorderWidth: CGFloat = 0.75

    var body: some View {
        ViewThatFits(in: .vertical) {
            popoverContent
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.vertical) {
                popoverContent
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: 340)
        .background(
            LinearGradient(
                stops: [
                    .init(color: Color(hex: 0x403210), location: 0.00),
                    .init(color: Color(hex: 0x352B16), location: 0.30),
                    .init(color: Color(hex: 0x29231A), location: 0.55),
                    .init(color: Color(hex: 0x1D191B), location: 0.82),
                    .init(color: Color(hex: 0x16151B), location: 1.00)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var popoverContent: some View {
        let s = state.statusSnapshot
        let score = s?.healthScore ?? 94
        let label = score >= 85 ? "Excellent" : (score >= 65 ? "Good" : (score >= 45 ? "Fair" : "Needs Attention"))
        let chip = (s?.hardware?.cpuModel ?? "Apple Silicon").replacingOccurrences(of: "Apple ", with: "")
        let ram = (s?.hardware?.totalRAM ?? "36 GB").replacingOccurrences(of: ".0 ", with: " ")
        let osFull = s?.hardware?.osVersion ?? "macOS"
        let uptimeText = formatLongUptime(seconds: s?.uptimeSeconds, fallback: s?.uptime ?? "—")

        return VStack(alignment: .leading, spacing: 8.5) {
            // Top Health Header (exact vertical lock: 94 cap at y=22.5..41.5, pills at y=59..66, Row 1 at y=79.5)
            VStack(alignment: .leading, spacing: 8.5) {
                HStack(alignment: .center, spacing: 8) {
                    Button {
                        state.selectedTab = .status
                        onOpenMainWindow()
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: "sun.max.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(Color(hex: 0x55D394))
                                .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 2 }
                            Text("\(score)")
                                .font(.system(size: 26, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(Color.white)
                            Text(label)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.84))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .handCursor()

                    Spacer(minLength: 8)

                    if let release = state.availableUpdate {
                        MenuBarUpdateCapsule(version: release.version) {
                            state.presentAvailableUpdate()
                            onOpenMainWindow()
                        }
                    }
                }

                HStack(spacing: 4.5) {
                    ClickableBadgePill(text: chip, rows: state.hardwarePopoverRows(), compact: true)
                    ClickableBadgePill(text: ram, rows: state.memoryPopoverRows(), compact: true)
                    ClickableBadgePill(text: osFull, rows: state.hardwarePopoverRows(), compact: true)
                    ClickableBadgePill(text: "up \(uptimeText)", rows: state.hardwarePopoverRows(), compact: true)
                }
            }

            // 2x3 Mini Bento Grid (exact measured 109.5pt x 3 rows with 8.5pt vertical / 8pt horizontal gaps)
            HStack(spacing: 8) {
                miniCPUCard
                miniGPUCard
            }
            .frame(height: 109.5)

            HStack(spacing: 8) {
                miniMemCard
                miniDiskCard
            }
            .frame(height: 109.5)

            HStack(spacing: 8) {
                miniNetCard
                miniFanCard
            }
            .frame(height: 109.5)

            // Full-width Battery Card (exact measured 88.5pt height)
            miniBatteryCard
                .frame(height: 88.5)

            // Top 5 Processes Card (exact measured 174.5pt height + 3-tier CPU colors)
            miniProcessesCard
                .frame(height: 174.5)

            // Unified Bottom Tools + Clean History Card (exact measured 91pt height)
            bottomToolsAndHistoryCard
                .frame(height: 91)

            // Bottom Action Row
            Button {
                onOpenMainWindow()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 12.5))
                    Text("Open Mirix Cleaner")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(Color(hex: 0x55D497))
                .frame(maxWidth: .infinity)
                .frame(height: 18)
            }
            .buttonStyle(.plain)
            .handCursor()
            .overlay(alignment: .trailing) {
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Text("Quit")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.white.opacity(0.58))
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .handCursor()
                .help("Quit Mirix Cleaner")
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 16.5)
        .padding(.bottom, 5)
        .frame(width: 340)
    }

    // MARK: - 2x3 Cards

    private var miniCPUCard: some View {
        let cpu = state.statusSnapshot?.cpu
        let usage = Int((cpu?.usage ?? 0).rounded())
        let cores = cpu?.perCore ?? Array(repeating: 4.0, count: 14)
        let eCores = cpu?.eCoreCount ?? 4
        let smcTemp = state.smcSnapshot?.cpuTemp ?? 0
        let temp = smcTemp > 0 ? smcTemp : (state.statusSnapshot?.thermal?.cpuTemp ?? 0)
        let cpuW = state.estimatedCPUPowerWatts(usage: Double(usage))

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11, padding: 0, borderWidth: cardBorderWidth) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 4.5) {
                        Image(systemName: "cpu")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(hex: 0x5BC489))
                        Text("CPU")
                            .font(.system(size: 10.8, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                    }
                    Spacer()
                    ClickableBadgePill(
                        text: temp > 0 ? "\(Int(temp.rounded()))°C" : "\(cpu?.coreCount ?? 0)C",
                        rows: state.cpuPopoverRows(),
                        compact: true
                    )
                }

                HStack(alignment: .firstTextBaseline, spacing: 2.5) {
                    Text("\(usage)")
                        .font(.system(size: 19, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("%")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 3.5)

                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(Array(cores.prefix(14).enumerated()), id: \.offset) { idx, v in
                        let h = v < 5 ? 1.5 : max(2.8, 12.0 * min(1.0, v / 50.0))
                        RoundedRectangle(cornerRadius: 1.2)
                            .fill(idx < eCores ? Color(hex: 0x5592E2) : Color(hex: 0x4DCB86))
                            .frame(maxWidth: .infinity)
                            .frame(height: h)
                    }
                }
                .frame(height: 13, alignment: .bottom)
                .padding(.top, 6)

                Spacer(minLength: 4)

                Text("\(usage < 25 ? "idle" : (usage <= 65 ? "normal" : "high")) · \(String(format: "%.1fW", cpuW))")
                    .font(.system(size: 10.8))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.62))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var miniGPUCard: some View {
        let gpu = state.statusSnapshot?.gpu?.first
        let liveGPU = state.gpuHistory.last ?? 0
        let usage = Int(liveGPU.rounded())
        let smcTemp = state.smcSnapshot?.gpuTemp ?? 0
        let temp = smcTemp > 0 ? smcTemp : (state.statusSnapshot?.thermal?.gpuTemp ?? 0)
        let gpuW = state.estimatedGPUPowerWatts(usage: liveGPU)

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11, padding: 0, borderWidth: cardBorderWidth) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 4.5) {
                        GPUCardIcon(color: Color(hex: 0xDE9C4B), size: 10.5)
                        Text("GPU")
                            .font(.system(size: 10.8, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                    }
                    Spacer()
                    ClickableBadgePill(
                        text: temp > 0 ? "\(Int(temp.rounded()))°C" : "\(gpu?.coreCount ?? 0)C",
                        rows: state.gpuPopoverRows(),
                        compact: true
                    )
                }

                HStack(alignment: .firstTextBaseline, spacing: 2.5) {
                    Text("\(usage)")
                        .font(.system(size: 19, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("%")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 3.5)

                SparklineView(values: state.gpuHistory, color: Color(hex: 0xD89A4E), fillGradient: true, minMaxFixed: 0...100)
                    .frame(height: 16)
                    .padding(.top, 3)

                Spacer(minLength: 4)

                Text("\(usage < 25 ? "idle" : (usage <= 65 ? "normal" : "high")) · \(String(format: "%.1fW", gpuW))")
                    .font(.system(size: 10.8))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.62))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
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

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11, padding: 0, borderWidth: cardBorderWidth) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 4.5) {
                        Image(systemName: "memorychip")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(hex: 0xE2C15B))
                        Text("MEM")
                            .font(.system(size: 10.8, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                    }
                    Spacer()
                    ClickableBadgePill(text: pressureLabel, rows: state.memoryPopoverRows(), compact: true)
                }

                HStack(alignment: .firstTextBaseline, spacing: 2.5) {
                    Text("\(pct)")
                        .font(.system(size: 19, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("%")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 3.5)

                SparklineView(values: state.memHistory, color: Color(hex: 0xE0C060), fillGradient: true, minMaxFixed: 0...100)
                    .frame(height: 17)
                    .padding(.top, 2.5)

                Spacer(minLength: 4)

                Text("\(ByteFormatter.formatMemory(usedBytes)) / \(ByteFormatter.formatMemoryShort(totalBytes))")
                    .font(.system(size: 10.8))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var miniDiskCard: some View {
        let disk = state.statusSnapshot?.disks?.first
        let total = disk?.total ?? state.analyzeDiskTotal
        let used = disk?.used ?? state.analyzeDiskUsed
        let free = max(0, total - used)
        let pct = Int((disk?.usedPercent ?? (total > 0 ? Double(used) / Double(total) * 100 : 0)).rounded())
        let freeParts = ByteFormatter.formatShort(free).split(separator: " ")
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

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11, padding: 0, borderWidth: cardBorderWidth) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 4.5) {
                        Image(systemName: "cylinder.split.1x2")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(hex: 0x6F9FE5))
                        Text("Free space")
                            .font(.system(size: 10.8, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: 2)
                    ClickableBadgePill(text: ByteFormatter.formatShort(total), rows: state.diskPopoverRows(), compact: true, action: trashAction)
                }

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(freeParts.first.map(String.init) ?? "0")
                        .font(.system(size: 19, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text(freeParts.dropFirst().joined(separator: " "))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 3.5)

                GeometryReader { geo in
                    let usedW = geo.size.width * min(1, max(0.05, Double(pct) / 100.0))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.085))
                        Capsule()
                            .fill(Color(hex: 0x567EB8))
                            .frame(width: usedW)
                    }
                }
                .frame(height: 7.5)
                .padding(.top, 9.5)

                Spacer(minLength: 4)

                Text("\(ByteFormatter.formatShort(used)) used · \(pct)%")
                    .font(.system(size: 10.8))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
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
        let uploadLabel = txMB < 0.001 ? "Upload <1 KB/s" : "\(txTuple.value) \(txTuple.unit)"

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11, padding: 0, borderWidth: cardBorderWidth) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 4.5) {
                        Image(systemName: "globe")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(hex: 0x5B9EE8))
                        Text("Network")
                            .font(.system(size: 10.8, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                    }
                    Spacer()
                    ClickableBadgePill(text: badge, rows: state.networkPopoverRows(), compact: true)
                }

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(rxTuple.value)
                        .font(.system(size: 19, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text(rxTuple.unit)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 3.5)

                DualSparklineView(
                    primaryValues: state.netRxHistory.map { $0 * 1000 },
                    secondaryValues: state.netTxHistory.map { $0 * 1000 },
                    primaryColor: Color(hex: 0x54B2E5),
                    secondaryColor: Color(hex: 0x5BD99E),
                    minFloor: 35.0
                )
                .frame(height: 16)
                .padding(.top, 5)

                Spacer(minLength: 4)

                HStack {
                    Text(uploadLabel)
                        .foregroundStyle(Color.white.opacity(0.62))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        state.toggleLowLag()
                        showLowLagPopover = true
                    } label: {
                        Text(state.lowLagEnabled ? "Low Lag ●" : "Low Lag")
                            .fontWeight(.medium)
                            .foregroundStyle(state.lowLagEnabled ? Color(hex: 0x5BE2A2) : Color.white.opacity(0.80))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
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
                .font(.system(size: 10.8))
                .monospacedDigit()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var miniFanCard: some View {
        let smc = state.smcSnapshot
        let rpm = smc?.averageRPM ?? (state.statusSnapshot?.thermal?.fanSpeed ?? 0)
        let loadPct = smc?.loadPercent ?? 0

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11, padding: 0, borderWidth: cardBorderWidth) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    HStack(spacing: 4.5) {
                        Image(systemName: "fanblades")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(hex: 0xC6A254))
                        Text("Fan")
                            .font(.system(size: 10.8, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.74))
                    }
                    Spacer()
                    ClickableBadgePill(text: "Speed \(loadPct)%", rows: state.fanPopoverRows(), compact: true)
                }

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(verbatim: ByteFormatter.formatSpacedInt(rpm))
                        .font(.system(size: 19, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                    Text("RPM")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56))
                }
                .padding(.top, 3.5)

                Text(state.fanStatusText)
                    .font(.system(size: 10.8))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
                    .padding(.top, 3)

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    ForEach(FanPreset.allCases) { p in
                        let active = state.selectedFanPreset == p
                        Button(p.rawValue) {
                            Task { await state.setFanPreset(p) }
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isApplyingFan)
                        .font(.system(size: 10.6, weight: active ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(active ? Color(hex: 0xF0E8D4) : Color.white.opacity(0.66))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule().fill(active ? Color(hex: 0xC9A85B).opacity(0.26) : Color.white.opacity(0.065))
                        )
                        .handCursor(!state.isApplyingFan)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Battery Card (88.5pt exact height)

    private var miniBatteryCard: some View {
        let bat = state.statusSnapshot?.batteries?.first
        let smart = state.batteryTelemetry
        let hasInternalBattery = smart.hasInternalBattery || !(state.statusSnapshot?.batteries?.isEmpty ?? true)
        let pct = Int((smart.currentPercent > 0 ? smart.currentPercent : (bat?.percent ?? 100)).rounded())
        let cycles = smart.cycleCount > 0 ? smart.cycleCount : (bat?.cycleCount ?? 0)
        let cap = bat?.capacity ?? (smart.designCapacityMAh > 0 ? Int((Double(smart.fullChargeCapacityMAh) / Double(smart.designCapacityMAh) * 100.0).rounded()) : 100)
        let ratedWatts = state.adapterWatts > 0 ? state.adapterWatts : smart.adapterRatedWatts
        let isPlugged = hasInternalBattery ? state.isPluggedIn : true
        let statusLine = isPlugged
            ? (smart.isCharging ? "Charging" : ((smart.fullyCharged || pct >= 100) ? "Charged" : "Not Charging"))
            : "On Battery"
        let macStatusLabel = smart.isCharging
            ? "Charging"
            : (isPlugged ? ((smart.fullyCharged || pct >= 100) ? "Charged" : "Not Charging") : "On Battery")

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11, padding: 0, borderWidth: cardBorderWidth) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: hasInternalBattery ? "battery.100" : "powerplug")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: 0x5BC489))
                    Text(hasInternalBattery ? "Battery" : "Power")
                        .font(.system(size: 10.8, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.82))
                    if hasInternalBattery {
                        Text("\(cycles) cycles")
                            .font(.system(size: 10.8))
                            .foregroundStyle(Color.white.opacity(0.58))
                    }
                    Spacer()
                    if hasInternalBattery {
                        ClickableBadgePill(text: "\(cap)% Health", rows: state.batteryPopoverRows(), compact: true)
                    }
                }

                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            if hasInternalBattery {
                                Text("\(pct)%")
                                    .font(.system(size: 21.5, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.white)
                            } else {
                                Text("AC Power")
                                    .font(.system(size: 19, weight: .bold))
                                    .foregroundStyle(Color.white)
                            }
                            if isPlugged && ratedWatts > 0 {
                                HStack(spacing: 2) {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 9.5))
                                    Text("\(ratedWatts)W")
                                        .font(.system(size: 12, weight: .semibold))
                                        .monospacedDigit()
                                }
                                .foregroundStyle(Color.white.opacity(0.78))
                            }
                        }
                        Spacer(minLength: 4)
                        Text(hasInternalBattery ? statusLine : "Connected to AC power")
                            .font(.system(size: 10.8))
                            .foregroundStyle(Color.white.opacity(0.62))
                    }

                    Spacer()

                    if hasInternalBattery || !state.batteryAccessories.isEmpty {
                        HStack(spacing: 7) {
                            if hasInternalBattery {
                                miniDeviceRing(symbol: "laptopcomputer", fraction: Double(pct) / 100.0, showBolt: smart.isCharging, tip: "MacBook · \(pct)% · \(macStatusLabel)")
                            }
                            ForEach(state.batteryAccessories) { acc in
                                miniDeviceRing(
                                    symbol: acc.symbol,
                                    fraction: Double(acc.percent) / 100.0,
                                    showBolt: acc.isCharging,
                                    tip: "\(acc.name) · \(acc.percent)%\(acc.isCharging ? " · Charging" : "")"
                                )
                            }
                        }
                        .offset(y: -7)
                    }
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    private func miniDeviceRing(symbol: String, fraction: Double, showBolt: Bool, tip: String) -> some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.14), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: min(1.0, max(0.08, fraction)))
                .stroke(Color(hex: 0x58C48B), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.86))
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

    // MARK: - Top Processes Card (175pt exact height + 3-tier CPU colors matching Mole)

    private var miniProcessesCard: some View {
        let source = state.liveProcesses.isEmpty ? (state.statusSnapshot?.topProcesses ?? []) : state.liveProcesses
        let sorted = state.menuBarSortByCPU
            ? source.sorted { ($0.cpu ?? 0) > ($1.cpu ?? 0) }
            : source.sorted { ($0.memoryBytes ?? 0) > ($1.memoryBytes ?? 0) }
        let procs = Array(sorted.prefix(5))

        return BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11, padding: 0, borderWidth: cardBorderWidth) {
            VStack(spacing: 0) {
                HStack {
                    Text("Top Processes")
                        .font(.system(size: 10.8, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.58))
                    Spacer()
                    Button {
                        state.menuBarSortByCPU = false
                    } label: {
                        Text("Memory")
                            .font(.system(size: 10.8, weight: !state.menuBarSortByCPU ? .semibold : .regular))
                            .foregroundStyle(Color.white.opacity(!state.menuBarSortByCPU ? 0.95 : 0.50))
                            .frame(width: 66, alignment: .trailing)
                    }
                    .buttonStyle(.plain)
                    .handCursor()

                    Button {
                        state.menuBarSortByCPU = true
                    } label: {
                        Text("% CPU")
                            .font(.system(size: 10.8, weight: state.menuBarSortByCPU ? .semibold : .regular))
                            .foregroundStyle(Color.white.opacity(state.menuBarSortByCPU ? 0.95 : 0.50))
                            .frame(width: 46, alignment: .trailing)
                    }
                    .buttonStyle(.plain)
                    .handCursor()

                    Color.clear.frame(width: 12, height: 10)
                }

                Spacer(minLength: 13)

                ForEach(Array(procs.enumerated()), id: \.element.id) { idx, p in
                    let cpu = p.cpu ?? 0
                    let pid = p.pid ?? 0
                    let cpuColor: Color = cpu >= 100
                        ? Color(hex: 0xEF6B6E)
                        : (cpu >= 30 ? Color(hex: 0xE5A24C) : Color.white.opacity(0.76))

                    HStack {
                        Text(p.name ?? "Unknown")
                            .font(.system(size: 11.6, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.90))
                            .lineLimit(1)
                        Spacer()
                        Text(ByteFormatter.formatMemory(p.memoryBytes ?? 0))
                            .font(.system(size: 11.2))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.68))
                            .frame(width: 66, alignment: .trailing)
                        Text(String(format: "%.1f", cpu))
                            .font(.system(size: 11.2, weight: cpu >= 30 ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(cpuColor)
                            .frame(width: 46, alignment: .trailing)
                        Menu {
                            Button("Why is this running?") {
                                state.selectedTab = .status
                                state.openProcessInspector(for: p)
                                onOpenMainWindow()
                            }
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
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color.white.opacity(0.46))
                                .frame(width: 12, height: 14)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(width: 12)
                        .handCursor()
                    }

                    if idx < procs.count - 1 {
                        Spacer(minLength: 6)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 13)
            .padding(.bottom, 12)
        }
    }

    // MARK: - Unified Bottom Tools & Clean History Card (91pt exact height: 36pt + 55pt)

    private var bottomToolsAndHistoryCard: some View {
        BentoCard(fill: cardFill, border: cardBorder, cornerRadius: 11, padding: 0, borderWidth: cardBorderWidth) {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "camera")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.white.opacity(0.55))
                        Image(systemName: state.isMicrophoneInUse ? "mic.fill" : "mic")
                            .font(.system(size: 12.5))
                            .foregroundStyle(state.isMicrophoneInUse ? AppTheme.amber : Color.white.opacity(0.55))
                        Text(state.isMicrophoneInUse ? "Mic active" : "Not in use")
                            .font(.system(size: 11.2, weight: .medium))
                            .foregroundStyle(state.isMicrophoneInUse ? AppTheme.amber : Color.white.opacity(0.68))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Button {
                        state.toggleKeepAwake()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "cup.and.saucer")
                                .font(.system(size: 11.5))
                            Text("Awake")
                        }
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(state.keepScreenAwake ? AppTheme.amber : Color.white.opacity(0.76))
                    }
                    .buttonStyle(.plain)
                    .handCursor()

                    Button {
                        state.triggerCleanScreen()
                    } label: {
                        HStack(spacing: 5) {
                            ScreenWiperIcon(color: Color.white.opacity(0.76), size: 11.5)
                            Text("Screen")
                        }
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.76))
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }
                .padding(.horizontal, 11)
                .frame(height: 36)

                Divider().overlay(Color.white.opacity(0.07))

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
                .padding(.horizontal, 15)
                .frame(height: 54)
            }
        }
    }

    private func historyColumn(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 15, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Color.white)
            Text(label)
                .font(.system(size: 10.6))
                .foregroundStyle(Color.white.opacity(0.58))
        }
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

private struct MenuBarUpdateCapsule: View {
    let version: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 8.5, weight: .bold))
                Text("v\(version)")
                    .font(.system(size: 10.8, weight: .semibold))
                    .monospacedDigit()
            }
            .foregroundStyle(Color(hex: 0x5BE2A2))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(
                ZStack {
                    Capsule()
                        .fill(Color(hex: 0x161E19).opacity(isHovering ? 0.56 : 0.42))
                    Capsule()
                        .fill(Color(hex: 0x5BE2A2).opacity(isHovering ? 0.22 : 0.14))
                }
                .overlay(
                    Capsule()
                        .strokeBorder(Color(hex: 0x5BE2A2).opacity(isHovering ? 0.50 : 0.30), lineWidth: 0.85)
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in isHovering = hovering }
        .handCursor()
        .help("Update available: v\(version). Click to install.")
    }
}
