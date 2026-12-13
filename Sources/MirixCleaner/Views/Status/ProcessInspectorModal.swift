import SwiftUI
import AppKit

/// Process Detail Inspector modal replicating Mole's exact "Why is this running?" / row-click dialog.
struct ProcessInspectorModal: View {
    @Bindable var state: AppState
    let detail: ProcessDetailSnapshot

    @State private var copiedSummary = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.42)
                .ignoresSafeArea()
                .onTapGesture { dismiss() }

            VStack(alignment: .leading, spacing: 14) {
                // Header: Icon + Name + Dismiss
                HStack(spacing: 10) {
                    Image(nsImage: StatusService.iconForProcess(pid: detail.pid, name: detail.name))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 24, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 5.5))

                    Text(detail.name)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)

                    Spacer()

                    DismissCircleButton { dismiss() }
                }

                // Summary Line
                Text("\(detail.processCount) \(detail.processCount == 1 ? "process" : "processes") · CPU \(String(format: "%.1f%%", detail.totalCPU)) · MEM \(ByteFormatter.formatMemoryShort(detail.totalMemBytes)) · \(detail.user) · Started by \(detail.startedBy)")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.66))
                    .lineLimit(2)

                // Parent Process Chain Breadcrumb
                if !detail.parentChain.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(detail.parentChain.enumerated()), id: \.element.id) { idx, node in
                                let isLast = idx == detail.parentChain.count - 1
                                HStack(spacing: 4) {
                                    Text(node.name)
                                        .font(.system(size: 12, weight: isLast ? .semibold : .regular))
                                        .foregroundStyle(Color.white.opacity(isLast ? 0.94 : 0.62))
                                    Text(verbatim: "\(node.pid)")
                                        .font(.system(size: 11.5))
                                        .monospacedDigit()
                                        .foregroundStyle(Color.white.opacity(isLast ? 0.66 : 0.40))
                                }
                                if !isLast {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(Color.white.opacity(0.32))
                                }
                            }
                        }
                    }
                }

                // 3-Column Metrics Strip: Threads · Open Files · Started
                HStack(spacing: 0) {
                    metricCell(title: "Threads", value: "\(detail.threads)")
                        .frame(width: 136, alignment: .leading)
                    metricCell(title: "Open Files", value: "\(detail.openFiles)")
                        .frame(width: 136, alignment: .leading)
                    metricCell(title: "Started", value: detail.startedAgo)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 2)

                // Scrollable Body: Disk I/O, Executable, Command, Working Directory, Processes
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        infoBlock(
                            label: "Disk I/O",
                            value: "Read \(ByteFormatter.format(detail.diskReadBytes)) · Write \(ByteFormatter.format(detail.diskWriteBytes))"
                        )

                        infoBlock(label: "Executable", value: detail.executablePath)

                        infoBlock(label: "Command", value: detail.commandLine)

                        infoBlock(label: "Working Directory", value: detail.workingDirectory)

                        // Processes section
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Processes")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.48))

                            ForEach(detail.warnings, id: \.self) { warn in
                                Text(warn)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Color(hex: 0xE8A84C))
                            }

                            VStack(spacing: 5) {
                                ForEach(detail.children) { child in
                                    HStack(spacing: 12) {
                                        Text(child.name)
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(Color.white.opacity(0.88))
                                            .lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading)

                                        Text(verbatim: "\(child.pid)")
                                            .font(.system(size: 12))
                                            .monospacedDigit()
                                            .foregroundStyle(Color.white.opacity(0.55))
                                            .frame(width: 56, alignment: .trailing)

                                        Text(String(format: "%.1f%%", child.cpu))
                                            .font(.system(size: 12))
                                            .monospacedDigit()
                                            .foregroundStyle(Color.white.opacity(0.68))
                                            .frame(width: 48, alignment: .trailing)

                                        Text(ByteFormatter.formatMemoryShort(child.memoryBytes))
                                            .font(.system(size: 12))
                                            .monospacedDigit()
                                            .foregroundStyle(Color.white.opacity(0.76))
                                            .frame(width: 68, alignment: .trailing)
                                    }
                                }

                                if detail.extraCount > 0 {
                                    HStack {
                                        Text("\(detail.extraCount) more \(detail.extraCount == 1 ? "process" : "processes")")
                                            .font(.system(size: 12))
                                            .foregroundStyle(Color.white.opacity(0.48))
                                        Spacer()
                                        Text(ByteFormatter.formatMemoryShort(detail.extraMemBytes))
                                            .font(.system(size: 12))
                                            .monospacedDigit()
                                            .foregroundStyle(Color.white.opacity(0.56))
                                    }
                                    .padding(.top, 2)
                                }
                            }
                        }
                    }
                    .padding(.trailing, 4)
                }
                .frame(maxHeight: 380)

                // Footer Action Buttons
                HStack(spacing: 10) {
                    Spacer()

                    actionPill(title: copiedSummary ? "Copied" : "Copy Summary", isDestructive: false) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(detail.summaryText, forType: .string)
                        copiedSummary = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { copiedSummary = false }
                    }

                    actionPill(title: "Show in Finder", isDestructive: false) {
                        state.revealProcessInFinder(executablePath: detail.executablePath)
                    }

                    actionPill(title: "Terminate", isDestructive: false) {
                        state.terminateProcess(pid: detail.pid, force: false)
                        dismiss()
                    }

                    actionPill(title: "Force Quit", isDestructive: true) {
                        state.terminateProcess(pid: detail.pid, force: true)
                        dismiss()
                    }
                }
                .padding(.top, 4)
            }
            .padding(22)
            .frame(width: 564)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(hex: 0x2B271E).opacity(0.97))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.48), radius: 34, x: 0, y: 18)
            )
            .onExitCommand { dismiss() }
        }
    }

    private func dismiss() {
        withAnimation(.easeOut(duration: 0.16)) {
            state.inspectedProcess = nil
        }
    }

    private func metricCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.48))
            Text(value)
                .font(.system(size: 13.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.94))
        }
    }

    private func infoBlock(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.48))
            Text(value.isEmpty ? "—" : value)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.white.opacity(0.88))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func actionPill(title: String, isDestructive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isDestructive ? Color(hex: 0xF38B82) : Color.white.opacity(0.88))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    Capsule()
                        .fill(isDestructive ? Color(hex: 0xE57373).opacity(0.18) : Color.white.opacity(0.10))
                )
        }
        .buttonStyle(.plain)
        .handCursor()
    }
}
