import SwiftUI

struct AppsView: View {
    @Bindable var state: AppState
    @Namespace private var subTabNS
    @State private var showingUninstallConfirm = false
    private var palette: PlanetPalette { AppTheme.palette(for: .apps) }

    var body: some View {
        VStack(spacing: 0) {
            // Top Sub-navigation & Sort Toolbar
            toolbar
                .padding(.horizontal, 36)
                .padding(.top, 10)
                .padding(.bottom, 14)

            if let notice = state.appsNotice {
                let (iconName, iconColor): (String, Color) = {
                    switch notice.severity {
                    case .success: return ("checkmark.circle.fill", AppTheme.emerald)
                    case .warning: return ("exclamationmark.triangle.fill", Color(hex: 0xD59B5E))
                    case .error: return ("xmark.circle.fill", Color(hex: 0xE06C75))
                    }
                }()
                HStack(spacing: 8) {
                    Image(systemName: iconName)
                        .foregroundStyle(iconColor)
                    Text(notice.message)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .lineLimit(2)
                    Spacer()
                    Button {
                        state.appsNotice = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.white.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.06)))
                .padding(.horizontal, 36)
                .padding(.bottom, 10)
                .transition(.opacity)
            }

            switch state.appsSubTab {
            case .uninstall:
                uninstallContent
            case .updates:
                updatesContent
            case .startup:
                startupContent
            }
        }
        .animation(.easeInOut(duration: 0.22), value: state.appsNotice)
        .onAppear {
            state.loadAppsIfNeeded()
        }
        .onChange(of: state.appsSubTab) { _, tab in
            switch tab {
            case .uninstall: state.loadAppsIfNeeded()
            case .updates: state.loadUpdatesIfNeeded()
            case .startup: state.loadStartupIfNeeded()
            }
        }
        .alert(
            uninstallConfirmTitle,
            isPresented: $showingUninstallConfirm
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Uninstall \(state.selectedApps.count)", role: .destructive) {
                Task { await state.removeSelectedApps() }
            }
        } message: {
            Text(uninstallConfirmMessage)
        }
    }

    private var uninstallConfirmTitle: String {
        let count = state.selectedApps.count
        if count == 1, let only = state.selectedApps.first {
            return "Uninstall \(only.name)?"
        }
        return "Uninstall \(count) apps?"
    }

    private var uninstallConfirmMessage: String {
        let selected = state.selectedApps
        let names = selected.prefix(8).map(\.name)
        let extraCount = selected.count - names.count
        let namesLine = extraCount > 0
            ? names.joined(separator: ", ") + ", and \(extraCount) more"
            : names.joined(separator: ", ")
        let sizeText = ByteFormatter.format(state.selectedAppsTotalRemovalBytes)
        return "\(namesLine)\n\nSelected files (\(sizeText)) will be moved to Trash. Running apps will be asked to quit gracefully."
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            // Segmented capsule: Uninstall / Updates / Startup
            HStack(spacing: 2) {
                ForEach(AppsSubTab.allCases) { sub in
                    let active = state.appsSubTab == sub
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            state.appsSubTab = sub
                        }
                    } label: {
                        Text(sub.rawValue)
                            .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(Color.white.opacity(active ? 0.96 : 0.62))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background {
                                if active {
                                    Capsule()
                                        .fill(Color.white.opacity(0.13))
                                        .matchedGeometryEffect(id: "appsSubTab", in: subTabNS)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }
            }
            .padding(3)
            .background(Capsule().fill(Color.white.opacity(0.055)))

            // Refresh icon
            let refreshDisabled: Bool = {
                switch state.appsSubTab {
                case .uninstall: return state.isRemovingApps || state.isLoadingApps
                case .updates: return state.isLoadingUpdates || state.isLoadingApps || state.appUpdates.contains(where: \.isUpdating)
                case .startup: return state.isLoadingStartup || !state.togglingStartupIDs.isEmpty
                }
            }()
            let isRefreshing: Bool = {
                switch state.appsSubTab {
                case .uninstall: return state.isLoadingApps
                case .updates: return state.isLoadingUpdates
                case .startup: return state.isLoadingStartup
                }
            }()
            Button {
                Task {
                    switch state.appsSubTab {
                    case .uninstall: await state.refreshApps()
                    case .updates: await state.refreshUpdates()
                    case .startup: await state.refreshStartup()
                    }
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .opacity(isRefreshing ? 0 : 1)
                    .overlay {
                        if isRefreshing {
                            ProgressView().controlSize(.small).scaleEffect(0.85)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .handCursor(!refreshDisabled)
            .disabled(refreshDisabled)
            .opacity(refreshDisabled && !isRefreshing ? 0.4 : 1)
            .animation(.easeInOut(duration: 0.2), value: isRefreshing)

            Spacer()

            if state.appsSubTab == .uninstall {
                if state.isAppSearchVisible {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.white.opacity(0.5))
                        TextField("Search apps...", text: $state.appsSearchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.white)
                            .frame(width: 150)
                        Button {
                            state.appsSearchText = ""
                            withAnimation(.easeOut(duration: 0.18)) {
                                state.isAppSearchVisible = false
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                } else {
                    HStack(spacing: 16) {
                        ForEach(AppSortOrder.allCases) { order in
                            let active = state.appsSortOrder == order
                            Button {
                                if active {
                                    state.appsSortDescending.toggle()
                                } else {
                                    state.appsSortOrder = order
                                    state.appsSortDescending = order != .name
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Text(order.rawValue)
                                        .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                                        .foregroundStyle(Color.white.opacity(active ? 0.96 : 0.52))
                                    if active {
                                        Image(systemName: state.appsSortDescending ? "arrow.down" : "arrow.up")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(Color.white.opacity(0.85))
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .handCursor()
                        }
                    }

                    Button {
                        withAnimation(.easeOut(duration: 0.18)) {
                            state.isAppSearchVisible = true
                        }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.65))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }
            }
        }
    }

    // MARK: - Uninstall Tab

    private var uninstallContent: some View {
        VStack(spacing: 0) {
            // Section summary (exact Mole layout: "Installed Apps  32" on left, "12.06 GB" on right)
            HStack(spacing: 8) {
                Text("Installed Apps")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.88))
                Text("\(state.filteredSortedApps.count)")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.50))
                Spacer()
                Text(ByteFormatter.format(state.totalInstalledAppsBytes))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.54))
            }
            .padding(.horizontal, 42)
            .padding(.bottom, 10)

            if state.isLoadingApps && state.installedApps.isEmpty {
                Spacer(minLength: 48)
                CelestialPlanetView(planet: .mars, size: 236, isScanning: true)
                    .padding(.bottom, 34)
                Text("Scanning installed applications...")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.60))
                Spacer(minLength: 36)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(state.filteredSortedApps) { app in
                            AppRowCard(
                                app: app,
                                icon: state.icon(forAppPath: app.path),
                                palette: palette,
                                isSelectionLocked: state.isRemovingApps || state.isLoadingApps,
                                onToggleExpand: { state.toggleAppExpanded(app.id) },
                                onToggleSelect: { state.toggleAppSelected(app.id) },
                                onToggleLeftover: { lid in state.toggleAppLeftover(appID: app.id, leftoverID: lid) }
                            )
                        }
                    }
                    .padding(.horizontal, 36)
                    .padding(.bottom, 18)
                }
            }

            // Sticky bottom multi-select bar
            if !state.selectedApps.isEmpty {
                HStack(spacing: 12) {
                    // Selected app mini icons
                    HStack(spacing: 4) {
                        ForEach(state.selectedApps.prefix(5)) { app in
                            Image(nsImage: state.icon(forAppPath: app.path))
                                .resizable()
                                .frame(width: 24, height: 24)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }

                    let summaryLabel: String = {
                        if state.selectedApps.count == 1, let only = state.selectedApps.first {
                            return "\(only.name) · \(ByteFormatter.format(only.selectedRemovalBytes))"
                        }
                        return "\(state.selectedApps.count) apps · \(ByteFormatter.format(state.selectedAppsTotalRemovalBytes))"
                    }()

                    Text(summaryLabel)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.90))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Button("Clear selection") {
                        state.clearAppSelection()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.linkColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .handCursor()
                    .disabled(state.isRemovingApps || state.isLoadingApps)

                    if state.selectedAppsHasUnselectedPersonalData {
                        let extraBytes = state.selectedAppsMoreToReviewPersonalBytes
                        let label = extraBytes > 0
                            ? "Include data (+\(ByteFormatter.formatShort(extraBytes)))"
                            : "Include all data"
                        Button(label) {
                            state.selectAllUserDataForSelectedApps()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.76))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .handCursor()
                        .disabled(state.isRemovingApps || state.isLoadingApps)
                    }

                    Spacer()

                    PrimaryPillButton(
                        title: state.isRemovingApps ? "Uninstalling..." : "Uninstall \(state.selectedApps.count)",
                        minWidth: 168,
                        height: 44,
                        isDisabled: state.isRemovingApps || state.isLoadingApps
                    ) {
                        if !state.selectedApps.isEmpty {
                            showingUninstallConfirm = true
                        }
                    }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 14)
                .background(Color.black.opacity(0.18))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: state.selectedApps.isEmpty)
        .animation(.easeInOut(duration: 0.25), value: state.installedApps.isEmpty)
    }

    // MARK: - Updates Tab

    private var updatesContent: some View {
        VStack(spacing: 0) {
            if state.appUpdates.isEmpty {
                Spacer(minLength: 48)
                CelestialPlanetView(planet: .mars, size: 236, isScanning: state.isLoadingUpdates)
                    .padding(.bottom, 34)
                VStack(spacing: 8) {
                    Text(state.isLoadingUpdates ? "Checking Homebrew Cask updates..." : "All Homebrew apps are up to date")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.white)
                    Text("Click refresh to check for new cask versions.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .opacity(state.isLoadingUpdates ? 0 : 1)
                }
                .id(state.isLoadingUpdates)
                .transition(.phaseSwap)
                Spacer(minLength: 36)
            } else {
                let anyUpdating = state.appUpdates.contains(where: \.isUpdating)
                let pendingCount = state.appUpdates.filter { !$0.isUpdated }.count
                HStack(spacing: 8) {
                    Text("Updates Available")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.88))
                    Text("\(state.appUpdates.count)")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.50))
                    Spacer()
                    Button(anyUpdating ? "Updating..." : "Update All") {
                        Task {
                            let ids = state.appUpdates.filter { !$0.isUpdated && !$0.isUpdating }.map(\.id)
                            for id in ids {
                                await state.upgradeAppUpdate(id)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.linkColor.opacity(anyUpdating || pendingCount == 0 ? 0.45 : 1))
                    .disabled(anyUpdating || pendingCount == 0)
                    .handCursor(!(anyUpdating || pendingCount == 0))
                }
                .padding(.horizontal, 42)
                .padding(.bottom, 10)

                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(state.appUpdates) { item in
                            HStack(spacing: 13) {
                                if let appPath = item.appPath ?? state.installedApps.first(where: { $0.name.localizedCaseInsensitiveCompare(item.name) == .orderedSame })?.path {
                                    Image(nsImage: state.icon(forAppPath: appPath))
                                        .resizable()
                                        .interpolation(.high)
                                        .frame(width: 36, height: 36)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                } else {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(Color.white.opacity(0.08))
                                        Image(systemName: "shippingbox.fill")
                                            .font(.system(size: 16))
                                            .foregroundStyle(palette.accent)
                                    }
                                    .frame(width: 36, height: 36)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Color.white)
                                    HStack(spacing: 5) {
                                        Text(item.currentVersion)
                                            .foregroundStyle(Color.white.opacity(0.55))
                                        Text("→")
                                            .foregroundStyle(palette.accent)
                                        Text(item.latestVersion)
                                            .foregroundStyle(palette.accent)
                                        Text("·")
                                            .foregroundStyle(Color.white.opacity(0.38))
                                        Text("Homebrew")
                                            .foregroundStyle(Color.white.opacity(0.50))
                                    }
                                    .font(.system(size: 12))
                                    .monospacedDigit()

                                    if let err = item.errorMessage {
                                        Text(err)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(Color(hex: 0xE06C75))
                                            .lineLimit(2)
                                    }
                                }

                                Spacer()

                                if item.isUpdated {
                                    Label("Updated", systemImage: "checkmark.circle.fill")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(AppTheme.emerald)
                                        .transition(.phaseSwap)
                                } else if item.isUpdating {
                                    HStack(spacing: 7) {
                                        ProgressView().controlSize(.small).tint(.white)
                                        Text("Updating...")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(Color.white.opacity(0.68))
                                    }
                                    .transition(.phaseSwap)
                                } else {
                                    Button(item.errorMessage != nil ? "Retry" : "Update") {
                                        Task { await state.upgradeAppUpdate(item.id) }
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(palette.linkColor.opacity(anyUpdating ? 0.45 : 1))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 7)
                                    .background(Capsule().fill(Color.white.opacity(0.075)))
                                    .disabled(anyUpdating)
                                    .handCursor(!anyUpdating)
                                    .transition(.phaseSwap)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .animation(.easeInOut(duration: 0.2), value: item.isUpdating)
                            .animation(.easeInOut(duration: 0.2), value: item.isUpdated)
                        }
                    }
                    .padding(.horizontal, 36)
                    .padding(.bottom, 20)
                }
            }
        }
        // A refresh dims the current list instead of replacing it with a spinner.
        .opacity(state.isLoadingUpdates && !state.appUpdates.isEmpty ? 0.5 : 1)
        .disabled(state.isLoadingUpdates && !state.appUpdates.isEmpty)
        .animation(.easeInOut(duration: 0.25), value: state.isLoadingUpdates)
        .animation(.easeInOut(duration: 0.25), value: state.appUpdates.isEmpty)
    }

    // MARK: - Startup Tab

    private var startupContent: some View {
        let userItems = state.startupItems.filter { $0.scope == "User" }
        let sysItems = state.startupItems.filter { $0.scope != "User" }

        return VStack(spacing: 0) {
            if state.isLoadingStartup && state.startupItems.isEmpty {
                Spacer()
                ProgressView().tint(.white.opacity(0.7))
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if !userItems.isEmpty {
                            startupSection(title: "Login items", items: userItems, subtitleText: "User background service", allowToggle: true)
                        }
                        if !sysItems.isEmpty {
                            startupSection(title: "Background services", items: sysItems, subtitleText: "System background service", allowToggle: false)
                        }
                    }
                    .padding(.horizontal, 36)
                    .padding(.bottom, 22)
                }
            }
        }
        .opacity(state.isLoadingStartup && !state.startupItems.isEmpty ? 0.5 : 1)
        .disabled(state.isLoadingStartup)
        .animation(.easeInOut(duration: 0.25), value: state.isLoadingStartup)
    }

    private func startupSection(title: String, items: [StartupItem], subtitleText: String, allowToggle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.86))
                Text("\(items.count)")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.46))
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)

            ForEach(items) { item in
                HStack(spacing: 13) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                            )
                        Image(systemName: "gearshape")
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.68))
                    }
                    .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.label)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .lineLimit(1)
                        Text(subtitleText)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.50))
                            .lineLimit(1)
                    }

                    Spacer()

                    startupStatusBadge(for: item)

                    Toggle("", isOn: Binding(
                        get: { item.isEnabled },
                        set: { newValue in
                            guard allowToggle, !state.togglingStartupIDs.contains(item.id) else { return }
                            Task {
                                await state.toggleStartup(item.id, enable: newValue)
                            }
                        }
                    ))
                    .toggleStyle(.switch)
                    .tint(Color(hex: 0x4DCB86))
                    .controlSize(.small)
                    .labelsHidden()
                    .disabled(!allowToggle || state.togglingStartupIDs.contains(item.id))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contextMenu {
                    Button("Reveal plist in Finder") {
                        ShellRunner.revealInFinder(path: item.plistPath)
                    }
                }
            }
        }
    }

    private func startupStatusBadge(for item: StartupItem) -> some View {
        let (title, fgColor, bgColor): (String, Color, Color) = {
            if item.isRunning {
                return ("Running", Color(hex: 0x5CC489), Color(hex: 0x5CC489).opacity(0.14))
            }
            if item.isEnabled {
                return ("Enabled", Color.white.opacity(0.72), Color.white.opacity(0.08))
            }
            return ("Disabled", Color.white.opacity(0.45), Color.white.opacity(0.045))
        }()

        return Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(fgColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(bgColor))
    }
}

private struct AppRowCard: View {
    let app: InstalledApp
    let icon: NSImage
    let palette: PlanetPalette
    let isSelectionLocked: Bool
    let onToggleExpand: () -> Void
    let onToggleSelect: () -> Void
    let onToggleLeftover: (UUID) -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    HStack(spacing: 5) {
                        Text(app.version)
                        Text("·")
                        Text(ByteFormatter.format(app.appSizeBytes))
                        if app.dataSizeBytes >= 500_000_000 {
                            Text("·")
                            Text("\(ByteFormatter.format(app.dataSizeBytes)) data")
                        }
                        Text("·")
                        Text(app.activeStatusText)
                            .foregroundStyle(
                                app.isRunning && !app.isMenuBarApp
                                    ? Color(hex: 0x5CC489)
                                    : (app.isLongUnused ? Color(hex: 0xD59B5E) : Color.white.opacity(0.50))
                            )
                        if app.isAppStore {
                            Text("·")
                            Text("App Store")
                        } else if app.isHomebrewCask {
                            Text("·")
                            Text("Homebrew")
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .lineLimit(1)
                }

                Spacer()

                if app.isSelected || app.isExpanded {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            onToggleExpand()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if !app.leftoversScanned {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white.opacity(0.65))
                                Text("Scanning...")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.white.opacity(0.60))
                            } else {
                                Text("Removes \(ByteFormatter.formatShort(app.selectedRemovalBytes))")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.white.opacity(0.76))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                if app.moreToReviewBytes > 0 {
                                    Text("· +\(ByteFormatter.formatShort(app.moreToReviewBytes))")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.white.opacity(0.52))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            Image(systemName: app.isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.52))
                        }
                        .padding(.trailing, 8)
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }

                SoftCheckbox(
                    isChecked: app.isSelected,
                    tint: palette.checkboxFill,
                    action: onToggleSelect
                )
                .disabled(isSelectionLocked)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .handCursor()
            .onTapGesture {
                guard !isSelectionLocked else { return }
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    onToggleSelect()
                }
            }

            if app.isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if !app.leftoversScanned {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).tint(.white.opacity(0.7))
                            Text("Scanning associated caches, plists and containers...")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.white.opacity(0.55))
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                    } else {
                        leftoverSection(title: "Ready to remove", items: app.readyToRemoveItems, readOnly: false)
                        if !app.moreToReviewItems.isEmpty {
                            leftoverSection(title: "More to review (User data & settings)", items: app.moreToReviewItems, readOnly: false)
                        }
                        if !app.reviewOnlyItems.isEmpty {
                            leftoverSection(title: "System leftovers (Review only · Reveal in Finder)", items: app.reviewOnlyItems, readOnly: true)
                        }
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill((app.isSelected || app.isExpanded) ? Color.white.opacity(0.06) : (isHovering ? Color.white.opacity(0.032) : Color.clear))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder((app.isSelected || app.isExpanded) ? palette.cardBorder : Color.clear, lineWidth: 1)
                )
        )
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Reveal in Finder") {
                ShellRunner.revealInFinder(path: app.path)
            }
        }
    }

    @ViewBuilder
    private func leftoverSection(title: String, items: [AppLeftoverItem], readOnly: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.86))
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 3)

            ForEach(items) { item in
                HStack(spacing: 10) {
                    if readOnly {
                        Image(systemName: "info.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.42))
                            .frame(width: 15, height: 15)
                    } else {
                        SoftCheckbox(
                            isChecked: item.isSelected,
                            tint: palette.checkboxFill,
                            size: 15
                        ) {
                            onToggleLeftover(item.id)
                        }
                        .disabled(isSelectionLocked)
                    }

                    Text(item.kind.rawValue)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.86))
                        .lineLimit(1)
                        .frame(width: 130, alignment: .leading)

                    Text(item.displayPath)
                        .font(AppTheme.monoFont(size: 11.5))
                        .foregroundStyle(Color.white.opacity(0.48))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer()

                    if readOnly {
                        Button {
                            ShellRunner.revealInFinder(path: item.path)
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                        .handCursor()
                    }

                    Text(item.sizeBytes == 0 ? "Zero KB" : ByteFormatter.format(item.sizeBytes))
                        .font(AppTheme.monoFont(size: 11.5))
                        .foregroundStyle(Color.white.opacity(0.64))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .contextMenu {
                    Button("Reveal in Finder") {
                        ShellRunner.revealInFinder(path: item.path)
                    }
                }
            }
        }
    }
}
