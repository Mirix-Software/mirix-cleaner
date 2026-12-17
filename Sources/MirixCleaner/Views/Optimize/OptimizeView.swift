import SwiftUI

struct OptimizeView: View {
    @Bindable var state: AppState
    private var palette: PlanetPalette { AppTheme.palette(for: .optimize) }

    var body: some View {
        ZStack {
            if case .reviewing = state.optimizePhase {
                taskChecklistView
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
            } else {
                heroView
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.26), value: isReviewing)
    }

    private var isReviewing: Bool {
        if case .reviewing = state.optimizePhase { return true }
        return false
    }

    private var isRunning: Bool {
        if case .running = state.optimizePhase { return true }
        return false
    }

    private var heroView: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 48)

            CelestialPlanetView(
                planet: .mercury,
                size: 236,
                isScanning: isRunning
            )
            .padding(.bottom, 34)

            centerContent
                .frame(minHeight: 132)

            Spacer(minLength: 48)
        }
        .padding(.horizontal, 40)
    }

    @ViewBuilder
    private var centerContent: some View {
        switch state.optimizePhase {
        case .idle:
            VStack(spacing: 22) {
                Text(NavigationTab.optimize.loreQuote)
                    .font(AppTheme.serifQuoteFont(size: 15.5))
                    .foregroundStyle(Color.white.opacity(0.84))
                    .multilineTextAlignment(.center)
                    .lineSpacing(5)

                PrimaryPillButton(title: "Optimize") {
                    Task { await state.runOptimize() }
                }
            }

        case .running(let currentTask, let completed, let total):
            VStack(spacing: 14) {
                Text("Optimizing...")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Color.white)

                Text("\(currentTask) (\(min(completed + 1, max(total, 1)))/\(max(total, 1)))")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.58))

                ProgressView(value: Double(completed), total: Double(max(total, 1)))
                    .progressViewStyle(.linear)
                    .tint(.white.opacity(0.85))
                    .frame(width: 240)
            }

        case .completed(let count, let summary):
            VStack(spacing: 12) {
                Text("\(count) tasks optimized")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Color.white)

                HStack(spacing: 6) {
                    Text(summary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.58))
                    Text("·")
                        .foregroundStyle(Color.white.opacity(0.38))
                    Button("View details") {
                        state.optimizePhase = .reviewing
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .handCursor()
                }

                PrimaryPillButton(title: "Run again") {
                    Task { await state.runOptimize() }
                }
                .padding(.top, 8)
            }

        case .reviewing:
            EmptyView()
        }
    }

    private var taskChecklistView: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Maintenance Tasks")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(Color.white)
                    Text("Safe macOS maintenance actions powered by native tools and Mole catalog")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.54))
                }
                Spacer()
                DismissCircleButton {
                    state.optimizePhase = .idle
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 16)
            .padding(.bottom, 16)

            if state.isLoadingOptimizePreview {
                Spacer()
                VStack(spacing: 12) {
                    ProgressView().tint(.white.opacity(0.75))
                    Text("Running Mole diagnostic preview...")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.58))
                }
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(state.optimizeTasks.enumerated()), id: \.element.id) { idx, task in
                            if idx > 0 {
                                Divider().overlay(Color.white.opacity(0.06))
                            }
                            HStack(spacing: 12) {
                                SoftCheckbox(
                                    isChecked: task.isSelected,
                                    tint: palette.checkboxFill
                                ) {
                                    state.toggleOptimizeTask(task.id)
                                }

                                Image(systemName: task.iconName)
                                    .font(.system(size: 15))
                                    .foregroundStyle(Color.white.opacity(0.68))
                                    .frame(width: 24)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(task.title)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(Color.white)
                                    Text(task.subtitle)
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.white.opacity(0.50))
                                }

                                Spacer()

                                statusBadge(for: task.status)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(palette.cardFill)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(palette.cardBorder, lineWidth: 1)
                            )
                    )
                    .padding(.horizontal, 36)
                    .padding(.bottom, 18)
                }
            }

            HStack {
                Text("\(state.optimizeTasks.filter(\.isSelected).count) of \(state.optimizeTasks.count) selected")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.55))

                Spacer()

                PrimaryPillButton(
                    title: "Run Optimize",
                    minWidth: 180,
                    height: 44,
                    isDisabled: state.optimizeTasks.filter(\.isSelected).isEmpty
                ) {
                    Task { await state.runOptimize() }
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 16)
            .background(Color.black.opacity(0.14))
        }
    }

    @ViewBuilder
    private func statusBadge(for status: OptimizeTaskStatus) -> some View {
        switch status {
        case .pending:
            EmptyView()
        case .running:
            ProgressView().controlSize(.small).tint(.white)
        case .succeeded(let msg):
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.emerald)
                Text(msg)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.72))
            }
        case .skipped(let msg):
            Text(msg)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.45))
        case .failed(let msg):
            Text(msg)
                .font(.system(size: 11.5))
                .foregroundStyle(AppTheme.coral)
        }
    }

    private func quickUtilityPill(icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
                Text(label)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(active ? Color(hex: 0x15161A) : Color.white.opacity(0.72))
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(active ? Color.white : Color.white.opacity(0.07))
                    .overlay(
                        Capsule().strokeBorder(Color.white.opacity(active ? 0 : 0.08), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .handCursor()
    }
}
