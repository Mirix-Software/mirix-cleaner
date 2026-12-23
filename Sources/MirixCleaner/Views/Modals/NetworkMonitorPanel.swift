import SwiftUI
import AppKit

struct NetProcessTraffic: Identifiable, Sendable {
    var id: String { "\(name)_\(pid)" }
    let pid: Int
    let name: String
    let downloadKBps: Double
    let uploadKBps: Double
}

struct SpeedTestResult: Sendable {
    let downloadMbps: Double
    let uploadMbps: Double
    let responsivenessRPM: Int
    let interfaceName: String
}

/// Floating right-edge Network & Speed Test panel replicating Mole's exact panel (07_network_panel_full.png).
struct NetworkMonitorPanel: View {
    @Bindable var state: AppState
    @State private var activeTab: Int = 0 // 0 = Network, 1 = Speed Test

    var body: some View {
        HStack {
            Spacer()
            VStack(alignment: .leading, spacing: 14) {
                // Header: Network pill | Speed Test | Close
                HStack(spacing: 10) {
                    tabPill(icon: "globe", title: "Network", selected: activeTab == 0) {
                        activeTab = 0
                    }
                    tabPill(icon: "gauge.with.dots.needle.33percent", title: "Speed Test", selected: activeTab == 1) {
                        activeTab = 1
                    }
                    Spacer()
                    DismissCircleButton {
                        withAnimation(.easeOut(duration: 0.16)) {
                            state.showingNetworkPanel = false
                        }
                    }
                }

                if activeTab == 0 {
                    networkLiveBody
                } else {
                    speedTestBody
                }
            }
            .padding(16)
            .frame(width: 344)
            .frame(maxHeight: 620)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x352E1E).opacity(0.97), Color(hex: 0x1D1B18).opacity(0.98)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.50), radius: 28, x: -4, y: 12)
            )
            .padding(.trailing, 18)
            .padding(.top, 56)
            .onExitCommand {
                state.showingNetworkPanel = false
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .task(id: state.isMainWindowVisible && activeTab == 0) {
            guard state.isMainWindowVisible, activeTab == 0 else { return }
            while !Task.isCancelled {
                await state.refreshNetProcessesOnce()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var networkLiveBody: some View {
        let rx = ByteFormatter.formatRateCompact(state.liveNetRxMBs)
        let tx = ByteFormatter.formatRateCompact(state.liveNetTxMBs)
        let peak = max(state.netProcesses.map { $0.downloadKBps + $0.uploadKBps }.max() ?? 1.0, 1.0)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 28) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Circle().fill(Color(hex: 0x54B2E5)).frame(width: 6, height: 6)
                        Text("Download")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.white.opacity(0.62))
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(rx.value)
                            .font(.system(size: 24, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                        Text(rx.unit)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.56))
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Circle().fill(Color(hex: 0x5BD99E)).frame(width: 6, height: 6)
                        Text("Upload")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.white.opacity(0.62))
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(tx.value)
                            .font(.system(size: 24, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                        Text(tx.unit)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.56))
                    }
                }
                Spacer()
            }

            DualSparklineView(
                primaryValues: state.netRxHistory.map { $0 * 1000 },
                secondaryValues: state.netTxHistory.map { $0 * 1000 },
                primaryColor: Color(hex: 0x54B2E5),
                secondaryColor: Color(hex: 0x5BD99E),
                minFloor: 35.0
            )
            .frame(height: 62)

            ScrollView {
                LazyVStack(spacing: 9) {
                    ForEach(state.netProcesses) { item in
                        let frac = min(1.0, max(0.0, (item.downloadKBps + item.uploadKBps) / peak))
                        VStack(spacing: 4) {
                            HStack(spacing: 9) {
                                Image(nsImage: StatusService.iconForProcess(pid: item.pid, name: item.name))
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 20, height: 20)
                                    .clipShape(RoundedRectangle(cornerRadius: 4.5))

                                Text(item.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.92))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Text(formatKB(item.downloadKBps))
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.white.opacity(item.downloadKBps > 0 ? 0.80 : 0.44))
                                    .frame(width: 68, alignment: .trailing)

                                Text(formatKB(item.uploadKBps))
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.white.opacity(item.uploadKBps > 0 ? 0.72 : 0.44))
                                    .frame(width: 56, alignment: .trailing)
                            }

                            if frac > 0.01 {
                                GeometryReader { geo in
                                    Capsule()
                                        .fill(Color(hex: 0x54B2E5))
                                        .frame(width: max(3, geo.size.width * frac), height: 2)
                                }
                                .frame(height: 2)
                                .padding(.leading, 29)
                            }
                        }
                    }
                }
            }
        }
    }

    private var speedTestBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            if state.isRunningSpeedTest {
                Spacer(minLength: 40)
                VStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text("Measuring real download, upload & responsiveness...")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.66))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                Spacer(minLength: 40)
            } else if let res = state.speedTestResult {
                HStack(spacing: 16) {
                    speedMetricCard(title: "Download", value: String(format: "%.1f", res.downloadMbps), unit: "Mbps", color: Color(hex: 0x54B2E5))
                    speedMetricCard(title: "Upload", value: String(format: "%.1f", res.uploadMbps), unit: "Mbps", color: Color(hex: 0x5BD99E))
                }

                HStack {
                    Text("Responsiveness")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.58))
                    Spacer()
                    Text("\(res.responsivenessRPM) RPM")
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))

                Spacer(minLength: 12)

                PrimaryPillButton(title: "Test Again", minWidth: 200, height: 40) {
                    Task { await state.runNetworkSpeedTest() }
                }
                .frame(maxWidth: .infinity)
            } else {
                Spacer(minLength: 28)
                VStack(spacing: 14) {
                    Image(systemName: "gauge.with.dots.needle.33percent")
                        .font(.system(size: 32))
                        .foregroundStyle(Color(hex: 0x54B2E5))
                    Text("Apple Network Quality Test")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white)
                    Text("Runs macOS built-in networkQuality to measure real throughput and latency.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.56))
                        .multilineTextAlignment(.center)
                    PrimaryPillButton(title: "Start Speed Test", minWidth: 190, height: 40) {
                        Task { await state.runNetworkSpeedTest() }
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                Spacer(minLength: 28)
            }
        }
    }

    private func speedMetricCard(title: String, value: String, unit: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.62))
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 24, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white)
                Text(unit)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.54))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(0.06)))
    }

    private func tabPill(icon: String, title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(selected ? Color(hex: 0x54B2E5) : Color.white.opacity(0.55))
                Text(title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(Color.white.opacity(selected ? 0.94 : 0.60))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(Capsule().fill(selected ? Color.white.opacity(0.11) : Color.clear))
        }
        .buttonStyle(.plain)
        .handCursor()
    }

    private func formatKB(_ kb: Double) -> String {
        if kb >= 1000 {
            return String(format: "%.1f MB/s", kb / 1000.0)
        } else if kb >= 1.0 {
            return String(format: "%.0f KB/s", kb)
        } else if kb > 0.05 {
            return "<1 KB/s"
        } else {
            return "0 KB/s"
        }
    }
}
