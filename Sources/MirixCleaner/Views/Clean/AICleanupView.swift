import SwiftUI

struct AICleanupView: View {
    @Bindable var state: AppState
    @State private var expandedFullGroups: Set<String> = []
    private let initialEntryLimit = 30
    private var palette: PlanetPalette { AppTheme.aiCleanupPalette }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [palette.topBackground, palette.bottomBackground],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .movesInactiveWindow()

            VStack(spacing: 0) {
                // Header
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AI Cleanup & Care")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(Color.white)
                        Text("\(state.aiToolCount) AI tools, \(ByteFormatter.format(state.aiTotalBytes)) in all")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.white.opacity(0.55))
                    }
                    Spacer()
                    DismissCircleButton {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            state.showingAICleanup = false
                        }
                    }
                }
                .padding(.horizontal, 36)
                .padding(.top, 42)
                .padding(.bottom, 18)

                if let banner = state.aiCompletionBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(AppTheme.emerald)
                        Text(banner)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.88))
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 10).fill(AppTheme.emerald.opacity(0.14)))
                    .padding(.horizontal, 36)
                    .padding(.bottom, 12)
                    .transition(.opacity)
                }

                if state.aiIsScanning {
                    Spacer()
                    VStack(spacing: 14) {
                        PlanetSceneView(planet: .moon, isFastSpinning: true)
                            .frame(width: 72, height: 72)
                            .keepsWindowStill()
                        Text("Scanning AI tool caches, sessions and worktrees...")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.white.opacity(0.62))
                    }
                    .transition(.phaseSwap)
                    Spacer()
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            ForEach(AISectionKind.allCases) { section in
                                let sectionGroups = state.aiGroups.filter { $0.section == section }
                                if !sectionGroups.isEmpty {
                                    aiSectionBlock(section: section, groups: sectionGroups)
                                }
                            }
                        }
                        .padding(.horizontal, 36)
                        .padding(.bottom, 20)
                    }
                    .transition(.phaseSwap)
                }

                // Footer
                HStack {
                    Text("\(state.aiSelectedGroupCount) selected")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.58))

                    Spacer()

                    PrimaryPillButton(
                        title: state.aiIsCleaning
                            ? "Cleaning..."
                            : "Clean up · \(ByteFormatter.format(state.aiSelectedBytes))",
                        minWidth: 196,
                        height: 44,
                        isDisabled: state.aiSelectedBytes == 0 || state.aiIsCleaning
                    ) {
                        Task { await state.cleanSelectedAI() }
                    }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 16)
                .background(Color.black.opacity(0.14))
            }
            .animation(.easeInOut(duration: 0.25), value: state.aiIsScanning)
            .animation(.easeInOut(duration: 0.22), value: state.aiCompletionBanner)
        }
    }

    @ViewBuilder
    private func aiSectionBlock(section: AISectionKind, groups: [AICleanupGroup]) -> some View {
        let sectionBytes = groups.reduce(0) { $0 + $1.totalBytes }
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                HStack(spacing: 8) {
                    Text(section.rawValue)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.94))
                    Text(ByteFormatter.format(sectionBytes))
                        .font(AppTheme.monoFont(size: 11.5))
                        .foregroundStyle(Color.white.opacity(0.50))
                }
                Spacer()
                Text(section.safetyNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.45))
            }

            VStack(spacing: 0) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { idx, group in
                    if idx > 0 {
                        Divider().overlay(Color.white.opacity(0.06))
                    }
                    aiGroupRow(group: group)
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
        }
    }

    @ViewBuilder
    private func aiGroupRow(group: AICleanupGroup) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                SoftCheckbox(
                    isChecked: group.allSelected,
                    isPartial: group.partiallySelected,
                    tint: palette.checkboxFill
                ) {
                    state.toggleAIGroup(group.id)
                }
                .opacity(group.entries.isEmpty ? 0.35 : 1)
                .disabled(group.entries.isEmpty)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(group.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color.white)
                        if group.entries.count > 1 {
                            Text("\(group.selectedCount)/\(group.entries.count) selected")
                                .font(AppTheme.monoFont(size: 11.5))
                                .foregroundStyle(Color.white.opacity(0.46))
                        }
                    }
                    Text(group.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.50))
                        .lineLimit(1)
                }

                Spacer()

                if group.supportsAgeFilter {
                    Menu {
                        ForEach([7, 14, 30, 60, 90], id: \.self) { days in
                            Button("Older than \(days) days") {
                                state.aiAgeFilterDays = days
                                Task { await state.scanAICleanup() }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text("Older than \(state.aiAgeFilterDays) days")
                                .font(.system(size: 11.5, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.white.opacity(0.75))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .handCursor()
                }

                Text(ByteFormatter.format(group.selectedBytes > 0 ? group.selectedBytes : group.totalBytes))
                    .font(AppTheme.monoFont(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .frame(minWidth: 74, alignment: .trailing)

                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.44))
                    .rotationEffect(.degrees(group.isExpanded ? 180 : 0))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
            .handCursor()
            .onTapGesture {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    state.toggleAIGroupExpanded(group.id)
                }
            }

            if group.isExpanded && !group.entries.isEmpty {
                let isShowingAll = expandedFullGroups.contains(group.id)
                let displayedEntries = isShowingAll ? group.entries : Array(group.entries.prefix(initialEntryLimit))
                let hiddenCount = max(0, group.entries.count - displayedEntries.count)

                Divider().overlay(Color.white.opacity(0.05))
                LazyVStack(spacing: 0) {
                    ForEach(displayedEntries) { entry in
                        HStack(spacing: 10) {
                            SoftCheckbox(
                                isChecked: entry.isSelected,
                                tint: palette.checkboxFill,
                                size: 15
                            ) {
                                state.toggleAIEntry(groupID: group.id, entryID: entry.id)
                            }
                            Text(entry.name)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.85))
                                .frame(width: group.section == .sessions ? 340 : 185, alignment: .leading)
                                .lineLimit(1)
                            Text(
                                entry.extraPaths.isEmpty
                                    ? ShellRunner.displayPath(entry.path)
                                    : "\(ShellRunner.displayPath(entry.path)) (+\(entry.extraPaths.count) more)"
                            )
                                .font(AppTheme.monoFont(size: 11))
                                .foregroundStyle(Color.white.opacity(0.42))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(ByteFormatter.format(entry.sizeBytes))
                                .font(AppTheme.monoFont(size: 11.5))
                                .foregroundStyle(Color.white.opacity(0.72))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .contextMenu {
                            Button("Reveal in Finder") {
                                ShellRunner.revealInFinder(path: entry.path)
                            }
                        }
                    }

                    if hiddenCount > 0 {
                        Button {
                            expandedFullGroups.insert(group.id)
                        } label: {
                            Text("Show \(hiddenCount) more items")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(palette.linkColor)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 41)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                    } else if isShowingAll && group.entries.count > initialEntryLimit {
                        Button {
                            expandedFullGroups.remove(group.id)
                        } label: {
                            Text("Show fewer")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.55))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 41)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }
}
