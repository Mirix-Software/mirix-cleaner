import SwiftUI

struct AnalyzeView: View {
    @Bindable var state: AppState
    @State private var hoveredRowPath: String? = nil

    private var palette: PlanetPalette { AppTheme.palette(for: .analyze) }

    var body: some View {
        HStack(spacing: 18) {
            // Left Sidebar with 3D Jupiter + Folder List
            leftSidebar
                .frame(width: 210)

            // Right Breadcrumb + Disk Bar + Treemap (+ optional Select action bar)
            VStack(spacing: 10) {
                topInfoBar
                treemapArea
                if showsSelectionBar {
                    HStack(spacing: 12) {
                        Text("\(state.analyzeSelectedPaths.count) selected · \(ByteFormatter.format(state.analyzeSelectedTotalBytes))")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.90))
                        Button("Clear") {
                            state.analyzeSelectedPaths.removeAll()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.linkColor)
                        .handCursor()
                        Spacer()
                        PrimaryPillButton(title: "Move to Trash", minWidth: 150, height: 36) {
                            Task { await state.trashSelectedAnalyzeEntries() }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.24)))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: showsSelectionBar)
        }
        .padding(.horizontal, 26)
        .padding(.top, 12)
        .padding(.bottom, 18)
        .onAppear {
            state.loadAnalyzeIfNeeded()
        }
    }

    private var showsSelectionBar: Bool {
        state.analyzeSelectMode && !state.analyzeSelectedPaths.isEmpty
    }

    private var showsScanPlaceholder: Bool {
        state.analyzeIsLoading && state.analyzeEntries.isEmpty
    }

    private var leftSidebar: some View {
        let displayedList = state.analyzeSidebarMode == .thisFolder
            ? state.analyzeEntries
            : state.analyzeLargestFiles

        return VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 12) {
                CelestialPlanetView(
                    planet: .jupiter,
                    size: 112,
                    isScanning: state.analyzeIsLoading
                )
                .hangsAsOrnament(from: .windowEdge)
                if state.analyzeIsLoading && state.analyzeEntries.isEmpty {
                    Text("Scanning disk...")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.76))
                } else if state.analyzeIsLoading {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white.opacity(0.65))
                        Text("Scanning · \(ByteFormatter.formatShort(state.analyzeTotalEntriesBytes))")
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.76))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                } else {
                    Text("\(state.analyzeEntries.count) items · ≥ \(ByteFormatter.format(state.analyzeTotalEntriesBytes))")
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.76))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 2)

            // This Folder | Largest Files switcher matching Mole
            HStack(spacing: 14) {
                ForEach(AnalyzeSidebarMode.allCases) { mode in
                    let active = state.analyzeSidebarMode == mode
                    Button(mode.rawValue) {
                        withAnimation(.easeOut(duration: 0.16)) {
                            state.analyzeSidebarMode = mode
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: active ? .semibold : .regular))
                    .foregroundStyle(Color.white.opacity(active ? 0.94 : 0.48))
                    .handCursor()
                }
            }
            .padding(.top, 6)

            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(displayedList) { entry in
                        let isHover = hoveredRowPath == entry.path
                        let isSelected = state.analyzeSelectedPaths.contains(entry.path)
                        HStack(spacing: 9) {
                            if state.analyzeSelectMode {
                                SoftCheckbox(
                                    isChecked: isSelected,
                                    tint: palette.checkboxFill,
                                    size: 15
                                ) {
                                    state.toggleAnalyzeSelection(entry.path)
                                }
                            } else {
                                Image(systemName: sidebarIcon(for: entry))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Color.white.opacity(0.60))
                                    .frame(width: 16)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.92))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if state.analyzeSidebarMode == .largestFiles {
                                    let parentHint = ((entry.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
                                    Text("\(ByteFormatter.format(entry.size)) · \(parentHint)")
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .foregroundStyle(Color.white.opacity(0.52))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                } else {
                                    Text(ByteFormatter.format(entry.size))
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .foregroundStyle(Color.white.opacity(0.52))
                                }
                            }

                            Spacer()

                            if entry.isDir && !state.analyzeSelectMode {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(0.38))
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(isSelected ? palette.accent.opacity(0.16) : (isHover ? Color.white.opacity(0.08) : Color.clear))
                        )
                        .contentShape(Rectangle())
                        .handCursor()
                        .onHover { hovering in
                            hoveredRowPath = hovering ? entry.path : (hoveredRowPath == entry.path ? nil : hoveredRowPath)
                        }
                        .onTapGesture {
                            if state.analyzeSelectMode {
                                state.toggleAnalyzeSelection(entry.path)
                            } else if entry.isDir {
                                Task { await state.analyzePath(entry.path) }
                            } else {
                                ShellRunner.revealInFinder(path: entry.path)
                            }
                        }
                        .contextMenu {
                            if entry.isDir {
                                Button("Open Folder") {
                                    Task { await state.analyzePath(entry.path) }
                                }
                            }
                            Button("Reveal in Finder") {
                                ShellRunner.revealInFinder(path: entry.path)
                            }
                            Divider()
                            Button("Move to Trash", role: .destructive) {
                                Task { await state.trashAnalyzeEntry(entry) }
                            }
                        }
                    }
                }
            }

            Text("Right-click to move to Trash")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.38))
        }
    }

    private var topInfoBar: some View {
        HStack(spacing: 8) {
            // Breadcrumbs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(Array(breadcrumbSegments.enumerated()), id: \.offset) { idx, seg in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.36))
                        }
                        let isLast = idx == breadcrumbSegments.count - 1
                        Button(seg.label) {
                            if !isLast {
                                Task { await state.analyzePath(seg.path) }
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: isLast ? .semibold : .regular))
                        .foregroundStyle(Color.white.opacity(isLast ? 0.94 : 0.56))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .handCursor(!isLast)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            // Mini Disk Usage Bar + Refresh
            HStack(spacing: 10) {
                let ratio = state.analyzeDiskTotal > 0
                    ? min(1.0, max(0.0, Double(state.analyzeDiskUsed) / Double(state.analyzeDiskTotal)))
                    : 0.5

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.12))
                        .frame(width: 72, height: 4)
                    Capsule()
                        .fill(palette.accent)
                        .frame(width: 72 * ratio, height: 4)
                }

                Text("Files ≥ \(ByteFormatter.format(state.analyzeTotalEntriesBytes)) · Used \(ByteFormatter.formatShort(state.analyzeDiskUsed)) / \(ByteFormatter.formatShort(state.analyzeDiskTotal))")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(Color.white.opacity(0.58))

                Button(state.analyzeSelectMode ? "Done" : "Select") {
                    withAnimation(.easeOut(duration: 0.16)) {
                        state.analyzeSelectMode.toggle()
                        if !state.analyzeSelectMode {
                            state.analyzeSelectedPaths.removeAll()
                        }
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(state.analyzeSelectMode ? palette.accent : Color.white.opacity(0.86))
                .handCursor()

                Button {
                    Task { await state.analyzePath(state.analyzeCurrentPath, forceRefresh: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.65))
                }
                .buttonStyle(.plain)
                .handCursor()
            }
            .layoutPriority(1)
        }
        .padding(.horizontal, 4)
    }

    private var treemapArea: some View {
        ZStack {
            if showsScanPlaceholder {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.white.opacity(0.03))
                    .overlay(
                        VStack(spacing: 12) {
                            ProgressView().tint(.white.opacity(0.75))
                            Text("Analyzing disk usage...")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.white.opacity(0.58))
                        }
                    )
                    .transition(.phaseSwap)
            } else {
                TreemapView(
                    entries: state.analyzeTreemapEntries.isEmpty ? state.analyzeEntries : state.analyzeTreemapEntries,
                    isSelectMode: state.analyzeSelectMode,
                    selectedPaths: state.analyzeSelectedPaths,
                    onToggleSelect: { entry in
                        state.toggleAnalyzeSelection(entry.path)
                    },
                    onOpenFolder: { entry in
                        Task { await state.analyzePath(entry.path) }
                    },
                    onRevealInFinder: { entry in
                        ShellRunner.revealInFinder(path: entry.path)
                    },
                    onTrash: { entry in
                        Task { await state.trashAnalyzeEntry(entry) }
                    }
                )
                // Tiles are laid out anew on every scan snapshot, animating them makes them slide over each other.
                .transaction { $0.animation = nil }
                .transition(.phaseSwap)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showsScanPlaceholder)
    }

    private func sidebarIcon(for entry: AnalyzeEntry) -> String {
        if entry.isDir { return "folder" }
        let ext = (entry.name as NSString).pathExtension.lowercased()
        if ["mp4", "mov", "webm", "mkv", "avi"].contains(ext) { return "film" }
        if ["zip", "dmg", "pkg", "tar", "gz", "iso"].contains(ext) { return "archivebox" }
        if ["png", "jpg", "jpeg", "heic", "webp", "psd"].contains(ext) { return "photo" }
        return "doc.text"
    }

    private var breadcrumbSegments: [(label: String, path: String)] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let homeName = (home as NSString).lastPathComponent
        var result: [(String, String)] = [("Whole Disk", "/")]

        if state.analyzeCurrentPath == "/" {
            return result
        }
        if state.analyzeCurrentPath == home || state.analyzeCurrentPath.hasPrefix(home + "/") {
            result.append((homeName, home))
            let tail = String(state.analyzeCurrentPath.dropFirst(home.count))
            let parts = tail.split(separator: "/").map(String.init)
            var acc = home
            for part in parts {
                acc += "/\(part)"
                result.append((part, acc))
            }
            return result
        }

        let parts = state.analyzeCurrentPath.split(separator: "/").map(String.init)
        var acc = ""
        for part in parts {
            acc += "/\(part)"
            result.append((part, acc))
        }
        return result
    }
}
