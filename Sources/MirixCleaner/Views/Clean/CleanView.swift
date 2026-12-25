import SwiftUI
import AppKit

struct CleanView: View {
    @Bindable var state: AppState
    @State private var moonHover = false
    @State private var needsFullDiskAccess = false
    @Environment(\.newYearLook) private var newYearLook

    private var palette: PlanetPalette { AppTheme.palette(for: .clean) }

    var body: some View {
        ZStack {
            if case .reviewing = state.cleanPhase {
                CleanReviewView(state: state, needsFullDiskAccess: needsFullDiskAccess)
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
            } else {
                heroView
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.28), value: isReviewing)
        .onAppear {
            refreshFullDiskAccess()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshFullDiskAccess()
        }
    }

    private func refreshFullDiskAccess() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        needsFullDiskAccess = !ShellRunner.hasFullDiskAccess() || CleanService.isTrashAccessDenied(home: home)
    }

    private var isReviewing: Bool {
        if case .reviewing = state.cleanPhase { return true }
        return false
    }

    private var heroView: some View {
        ZStack {
            if newYearLook {
                newYearScenery
                    .transition(.opacity)
            }

            // Floating Moon button in top-right (always labeled below Moon, matching Mole 1-to-1)
            if state.showAICleanupMoon {
                VStack {
                    HStack {
                        Spacer()
                        Button {
                            state.openAICleanup()
                        } label: {
                            VStack(spacing: 8) {
                                ZStack {
                                    Circle()
                                        .fill(Color.white.opacity(moonHover ? 0.26 : 0.12))
                                        .frame(width: 32, height: 32)
                                        .blur(radius: moonHover ? 10 : 5)
                                    PlanetSceneView(planet: .moon, isFastSpinning: moonHover, interactiveDrag: false)
                                        .frame(width: 40, height: 40)
                                        .allowsHitTesting(false)
                                }
                                .hangsAsOrnament(from: .windowEdge, isTouched: moonHover)
                                .scaleEffect(moonHover ? 1.09 : 1.0)
                                Text("AI Tool Cleanup & Care")
                                    .font(.system(size: 11.5, weight: .regular))
                                    .foregroundStyle(Color.white.opacity(moonHover ? 0.92 : 0.72))
                                    .sheltersFromSnow()
                            }
                            .padding(6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                        .onHover { hovering in
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.8)) {
                                moonHover = hovering
                            }
                        }
                    }
                    .padding(.top, 96)
                    .padding(.trailing, 148)
                    Spacer()
                }
            }

            // Center Earth Hero
            VStack(spacing: 0) {
                Spacer(minLength: 48)

                CelestialPlanetView(
                    planet: .earth,
                    size: 236,
                    isScanning: isBusy
                )
                .hangsAsOrnament()
                .padding(.bottom, 34)

                statusSection
                    .id(state.cleanPhase.stage)
                    .transition(.phaseSwap)
                    .sheltersFromSnow()
                    .frame(minHeight: 132)

                if needsFullDiskAccess {
                    FullDiskAccessBanner()
                        .frame(maxWidth: 520)
                        .sheltersFromSnow()
                        .padding(.top, 18)
                }

                Spacer(minLength: 36)
            }
            .padding(.horizontal, 40)
            .animation(.easeInOut(duration: 0.25), value: state.cleanPhase.stage)
        }
    }

    private var newYearScenery: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let scale = min(1.32, size.height / 801 * 1.32, size.width / 1101 * 1.32)
            StarTree(progress: cleaningProgress, scale: scale)
                .position(x: size.width * 0.212, y: size.height * 0.446)
            SnowDrift()
        }
    }

    /// The tree lights up with the cleanup and stays lit after it.
    private var cleaningProgress: Double {
        if case .cleaning(_, let progress) = state.cleanPhase { return progress }
        return 1
    }

    /// What the last cleanup left and why.
    private var leftNotes: [String] {
        let browsers = state.browsersLeftOpen, builds = state.buildsLeftInUse
        var notes: [String] = []
        if !browsers.isEmpty {
            let names = browsers.formatted(.list(type: .and))
            notes.append(browsers.count == 1 ? "\(names) is still open, its cache was left" : "\(names) are still open, their caches were left")
        }
        if !builds.isEmpty {
            notes.append(builds.count == 1 ? "The build \(builds[0]) is in use, it was left" : "\(builds.count) builds are in use, they were left")
        }
        return notes
    }

    private var isBusy: Bool {
        switch state.cleanPhase {
        case .scanning, .cleaning: return true
        default: return false
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        switch state.cleanPhase {
        case .idle:
            VStack(spacing: 22) {
                Text(NavigationTab.clean.loreQuote)
                    .font(AppTheme.serifQuoteFont(size: 15.5))
                    .foregroundStyle(Color.white.opacity(0.84))
                    .multilineTextAlignment(.center)
                    .lineSpacing(5)

                PrimaryPillButton(title: "Scan your Mac", wearsSnow: true) {
                    Task { await state.startCleanScan() }
                }
            }

        case .scanning(let currentCategory, let bytesFound, let itemsFound):
            VStack(spacing: 14) {
                Text(bytesFound > 0 ? ByteFormatter.format(bytesFound) : "Scanning...")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.white)
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.25), value: bytesFound)

                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white.opacity(0.7))
                    Text("\(currentCategory) · \(itemsFound) items")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
            }

        case .found:
            VStack(spacing: 10) {
                Text("\(ByteFormatter.format(state.totalCleanBytes)) found")
                    .font(.system(size: 30, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white)

                HStack(spacing: 6) {
                    Text("\(state.totalCleanItemsCount) items in \(state.cleanCategoriesWithItemsCount) categories")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.56))
                    Text("·")
                        .foregroundStyle(Color.white.opacity(0.38))
                    Button("Scan again") {
                        Task { await state.startCleanScan() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.linkColor)
                    .handCursor()
                }

                PrimaryPillButton(title: "Review results", wearsSnow: true) {
                    withAnimation(.easeInOut(duration: 0.24)) {
                        state.cleanPhase = .reviewing
                    }
                }
                .padding(.top, 12)
            }

        case .cleaning(let currentItem, let progress):
            VStack(spacing: 14) {
                Text("Cleaning...")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Color.white)

                Text(currentItem)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.58))
                    .lineLimit(1)

                GlideProgressBar(value: progress, tint: palette.accent, glide: 0.2)
                    .frame(width: 240)
            }

        case .completed(let freedBytes, let removedItems):
            VStack(spacing: 10) {
                Text("\(ByteFormatter.format(freedBytes)) cleaned")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Color.white)

                HStack(spacing: 6) {
                    Text("\(removedItems) items removed cleanly")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.58))
                    Text("·")
                        .foregroundStyle(Color.white.opacity(0.38))
                    Button("Scan again") {
                        Task { await state.startCleanScan() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.linkColor)
                    .handCursor()
                }

                ForEach(leftNotes, id: \.self) { note in
                    Text(note)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.58))
                }

                if !state.cleanCategories.isEmpty {
                    PrimaryPillButton(title: "Review remaining", wearsSnow: true) {
                        state.cleanPhase = .reviewing
                    }
                    .padding(.top, 10)
                }
            }

        case .reviewing:
            EmptyView()
        }
    }
}

private struct CleanReviewView: View {
    @Bindable var state: AppState
    let needsFullDiskAccess: Bool
    @State private var confirmsUserData = false
    @State private var archives: [CleanItem] = []
    @State private var openBrowsers: [OpenBrowser] = []
    /// Browsers that the person agreed to quit.
    @State private var quitting: Set<String> = []
    private var palette: PlanetPalette { AppTheme.palette(for: .clean) }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Clean Review")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(Color.white)
                    Text("\(state.cleanCategoriesWithItemsCount) categories, \(ByteFormatter.format(state.totalCleanBytes)) in all")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
                Spacer()
                HStack(spacing: 10) {
                    Button {
                        state.openAICleanup()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "moon.stars.fill")
                                .font(.system(size: 11))
                            Text("AI Cleanup")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(Color.white.opacity(0.82))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .handCursor()

                    DismissCircleButton {
                        state.cleanPhase = .found
                    }
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 16)
            .padding(.bottom, 16)

            if needsFullDiskAccess {
                FullDiskAccessBanner()
                    .padding(.horizontal, 36)
                    .padding(.bottom, 12)
            }

            // Categories List
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(state.cleanCategories) { category in
                        CleanCategoryCard(
                            category: category,
                            palette: palette,
                            onToggleCategory: { archives = state.toggleCleanCategory(category.id) },
                            onToggleExpand: { state.toggleCleanCategoryExpanded(category.id) },
                            onToggleItem: { itemID in archives = state.toggleCleanItem(categoryID: category.id, itemID: itemID) }
                        )
                    }
                }
                .padding(.horizontal, 36)
                .padding(.bottom, 16)
            }
            .alert(archivesTitle, isPresented: Binding { !archives.isEmpty } set: { if !$0 { archives = [] } }, presenting: archives) { archives in
                Button("Leave Unchecked", role: .cancel) {}
                Button("Select Anyway") { state.selectCleanItems(archives) }
            } message: { archives in
                Text(archives.map { "\($0.name) has \($0.otherFiles.formatted()) other files." }.joined(separator: "\n")
                    + "\n\nIt may be a backup. A cleanup moves the whole archive to Trash.")
            }

            // Sticky Footer
            HStack {
                Text("\(state.selectedCleanItemsCount) selected")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.58))

                Spacer()

                PrimaryPillButton(
                    title: "Clean up · \(ByteFormatter.format(state.selectedCleanBytes))",
                    minWidth: 190,
                    height: 44,
                    isDisabled: state.selectedCleanItemsCount == 0
                ) {
                    Task {
                        openBrowsers = await state.openBrowsersToClean()
                        if openBrowsers.isEmpty { cleanUp(quitting: []) }
                    }
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 16)
            .background(Color.black.opacity(0.14))
            .alert(browsersTitle, isPresented: Binding { !openBrowsers.isEmpty } set: { if !$0 { openBrowsers = [] } }, presenting: openBrowsers) { browsers in
                Button("Cancel", role: .cancel) {}
                Button("Quit and Clean") { cleanUp(quitting: Set(browsers.map(\.name))) }
                Button("Skip") { cleanUp(quitting: []) }
            } message: { browsers in
                Text(browsersMessage(browsers))
            }
        }
        .alert("Delete app data permanently?", isPresented: $confirmsUserData) {
            Button("Cancel", role: .cancel) {}
            Button("Keep in Trash") {
                Task { await state.runCleanSelected(keepsUserData: true, quitting: quitting) }
            }
            Button("Delete Permanently", role: .destructive) {
                Task { await state.runCleanSelected(quitting: quitting) }
            }
        } message: {
            Text(userDataMessage)
        }
    }

    /// The next question opens after the previous one is gone.
    private func cleanUp(quitting browsers: Set<String>) {
        quitting = browsers
        Task {
            if state.userDataDeletedForGood.isEmpty {
                await state.runCleanSelected(quitting: browsers)
            } else {
                confirmsUserData = true
            }
        }
    }

    private var archivesTitle: String {
        archives.count == 1 ? "This archive holds more than a program" : "These archives hold more than a program"
    }

    private var browsersTitle: String {
        "Quit \(openBrowsers.map(\.name).formatted(.list(type: .and))) to clean?"
    }

    private func browsersMessage(_ browsers: [OpenBrowser]) -> String {
        let sizes = browsers.map { "\($0.name), about \(ByteFormatter.format($0.sizeBytes))" }.joined(separator: "\n")
        let them = browsers.count == 1 ? "it" : "them"
        return "\(sizes)\n\nMirix Cleaner quits \(them), cleans the cache and opens \(them) again. Private windows and unsent forms do not come back."
    }

    private var userDataMessage: String {
        let items = state.userDataDeletedForGood
        let names = items.prefix(5).map(\.name).joined(separator: ", ")
        let more = items.count > 5 ? ", and \(items.count - 5) more" : ""
        let size = ByteFormatter.format(items.reduce(0) { $0 + $1.sizeBytes })
        return "\(names)\(more)\n\nThis cleanup deletes this data (\(size)) right away, so it cannot be restored."
    }
}

private struct FullDiskAccessBanner: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.orange.opacity(0.92))

            Text("Full Disk Access is needed to scan ~/.Trash and system caches.")
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.78))
                .lineLimit(2)

            Spacer(minLength: 8)

            Button("Open Settings") {
                ShellRunner.openFullDiskAccessSettings()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.orange.opacity(0.28)))
            .overlay(Capsule().strokeBorder(Color.orange.opacity(0.45), lineWidth: 1))
            .handCursor()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.orange.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.24), lineWidth: 1)
                )
        )
    }
}

private struct CleanCategoryCard: View {
    let category: CleanCategory
    let palette: PlanetPalette
    let onToggleCategory: () -> Void
    let onToggleExpand: () -> Void
    let onToggleItem: (UUID) -> Void

    @State private var isHovering = false
    @State private var showAllItems = false

    private let initialVisibleLimit = 40

    var body: some View {
        VStack(spacing: 0) {
            // Section header
            HStack {
                HStack(spacing: 8) {
                    Text(category.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                    if !category.items.isEmpty {
                        Text(ByteFormatter.format(category.totalBytes))
                            .font(AppTheme.monoFont(size: 11.5))
                            .foregroundStyle(Color.white.opacity(0.48))
                    }
                }
                Spacer()
                Text(category.safetyNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.44))
            }
            .padding(.bottom, 7)

            // Main row card
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    SoftCheckbox(
                        isChecked: category.allSelected,
                        isPartial: category.partiallySelected,
                        tint: palette.checkboxFill,
                        action: onToggleCategory
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(category.title)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Color.white)
                            if !category.items.isEmpty {
                                Text("\(category.selectedCount)/\(category.items.count) selected")
                                    .font(AppTheme.monoFont(size: 11.5))
                                    .foregroundStyle(Color.white.opacity(0.45))
                            }
                        }
                        Text(category.subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.50))
                            .lineLimit(1)
                    }

                    Spacer()

                    Text(category.items.isEmpty
                        ? category.emptyLabel
                        : ByteFormatter.format(category.selectedBytes > 0 ? category.selectedBytes : category.totalBytes))
                        .font(AppTheme.monoFont(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(category.items.isEmpty ? 0.45 : 0.88))

                    if !category.items.isEmpty {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.45))
                            .rotationEffect(.degrees(category.isExpanded ? 180 : 0))
                            .animation(.easeOut(duration: 0.18), value: category.isExpanded)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
                .handCursor(!category.items.isEmpty)
                .onTapGesture {
                    guard !category.items.isEmpty else { return }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        onToggleExpand()
                    }
                }

                if category.isExpanded && !category.items.isEmpty {
                    let displayedItems = showAllItems ? category.items : Array(category.items.prefix(initialVisibleLimit))
                    let hiddenCount = max(0, category.items.count - displayedItems.count)

                    Divider().overlay(Color.white.opacity(0.06))
                    LazyVStack(spacing: 0) {
                        ForEach(displayedItems) { item in
                            HStack(spacing: 10) {
                                SoftCheckbox(
                                    isChecked: item.isSelected,
                                    tint: palette.checkboxFill,
                                    size: 15
                                ) {
                                    onToggleItem(item.id)
                                }

                                Text(item.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.86))
                                    .frame(width: 170, alignment: .leading)
                                    .lineLimit(1)

                                Text(item.detail)
                                    .font(AppTheme.monoFont(size: 11))
                                    .foregroundStyle(Color.white.opacity(0.42))
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                Spacer()

                                Text(ByteFormatter.format(item.sizeBytes))
                                    .font(AppTheme.monoFont(size: 11.5))
                                    .foregroundStyle(Color.white.opacity(0.72))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .contextMenu {
                                Button("Reveal in Finder") {
                                    ShellRunner.revealInFinder(path: item.path)
                                }
                            }
                        }

                        if hiddenCount > 0 {
                            Button {
                                showAllItems = true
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
                        } else if showAllItems && category.items.count > initialVisibleLimit {
                            Button {
                                showAllItems = false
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
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isHovering ? palette.cardHoverFill : palette.cardFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(palette.cardBorder, lineWidth: 1)
                    )
            )
            .onHover { isHovering = $0 }
        }
        .padding(.bottom, 6)
    }
}
