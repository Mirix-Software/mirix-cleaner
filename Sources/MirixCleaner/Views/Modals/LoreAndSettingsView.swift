import SwiftUI
import AppKit

/// Pure About / Solar System Lore modal.
struct AboutModalView: View {
    @Bindable var state: AppState

    var body: some View {
        ZStack {
            Color.black.opacity(0.46)
                .ignoresSafeArea()
                .onTapGesture { dismiss() }

            ZStack(alignment: .topTrailing) {
                VStack(alignment: .leading, spacing: 26) {
                    // Header: 74px Circular Logo + Serif Title + v1.0.0 + Poem
                    HStack(alignment: .center, spacing: 20) {
                        MirixEmblemView(size: 74)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("Mirix Cleaner")
                                    .font(.system(size: 26, weight: .bold, design: .serif))
                                    .foregroundStyle(Color.white)
                                Text("v\(AppUpdateService.currentVersion)")
                                    .font(AppTheme.monoFont(size: 12))
                                    .foregroundStyle(Color.white.opacity(0.44))
                            }

                            Text("Quiet orbits, clean space.\nA calm keeper powered by native macOS Swift APIs.")
                                .font(AppTheme.serifQuoteFont(size: 13.5))
                                .foregroundStyle(Color.white.opacity(0.76))
                                .lineSpacing(4)
                        }
                    }
                    .padding(.top, 4)

                    // 5 Celestial Planets Stack
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(NavigationTab.allCases) { tab in
                            HStack(spacing: 18) {
                                PlanetSceneView(planet: tab.planet, isFastSpinning: false, interactiveDrag: false, compactRender: true)
                                    .frame(width: 48, height: 48)
                                    .allowsHitTesting(false)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tab.planetDisplayName)
                                        .font(.system(size: 14.5, weight: .bold, design: .serif))
                                        .foregroundStyle(tab.loreAccentColor)
                                    Text(tab.loreQuote)
                                        .font(AppTheme.serifQuoteFont(size: 13))
                                        .foregroundStyle(Color.white.opacity(0.78))
                                        .lineSpacing(3)
                                }
                            }
                            .contentShape(Rectangle())
                            .handCursor()
                            .onTapGesture {
                                state.selectedTab = tab
                                dismiss()
                            }
                        }
                    }
                }
                .padding(.horizontal, 34)
                .padding(.vertical, 32)

                DismissCircleButton { dismiss() }
                    .padding(18)
            }
            .frame(width: 486)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x393E48).opacity(0.96), Color(hex: 0x262932).opacity(0.97)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.48), radius: 34, y: 14)
            )
            .onExitCommand { dismiss() }
        }
    }

    private func dismiss() {
        withAnimation(.easeInOut(duration: 0.18)) {
            state.showingAboutModal = false
        }
    }
}

/// 3-Tab Settings Modal (General | Tools | Menu Bar).
struct SettingsModalView: View {
    @Bindable var state: AppState
    @Namespace private var tabNS

    var body: some View {
        ZStack {
            Color.black.opacity(0.46)
                .ignoresSafeArea()
                .onTapGesture { dismiss() }

            VStack(spacing: 0) {
                // Header: Centered Pill Switcher + Top-Right Dismiss
                ZStack {
                    HStack(spacing: 3) {
                        ForEach(SettingsModalTab.allCases) { tab in
                            let active = state.settingsTab == tab
                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                    state.settingsTab = tab
                                }
                            } label: {
                                Text(tab.rawValue)
                                    .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? Color(hex: 0x15161A) : Color.white.opacity(0.72))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 6)
                                    .background {
                                        if active {
                                            Capsule()
                                                .fill(Color.white)
                                                .matchedGeometryEffect(id: "settingsPill", in: tabNS)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .handCursor()
                        }
                    }
                    .padding(3)
                    .background(Capsule().fill(Color.white.opacity(0.08)))

                    HStack {
                        Spacer()
                        DismissCircleButton { dismiss() }
                    }
                }
                .padding(.horizontal, 26)
                .padding(.top, 22)
                .padding(.bottom, 18)

                // Scrollable Body
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch state.settingsTab {
                        case .general:
                            generalTab
                        case .tools:
                            toolsTab
                        case .menuBar:
                            menuBarTab
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.bottom, 26)
                }
                .frame(height: 500)
            }
            .frame(width: 536)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x393E47).opacity(0.97), Color(hex: 0x262931).opacity(0.98)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.48), radius: 34, y: 14)
            )
            .onExitCommand { dismiss() }
        }
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("App Preferences")

            settingRow(title: "Launch at login", subtitle: "Menu bar tools are ready when you reach the desktop") {
                greenToggle(isOn: Binding(
                    get: { state.openAtLogin },
                    set: { _ in state.toggleOpenAtLogin() }
                ))
            }
            rowDivider

            settingRow(title: "Hide Dock icon", subtitle: "Remove Mirix Cleaner from the Dock while its window is closed") {
                greenToggle(isOn: Binding(
                    get: { state.hideDockIcon },
                    set: { _ in state.toggleHideDockIcon() }
                ))
            }
            rowDivider

            if state.isNewYearSeason {
                settingRow(title: "New Year look", subtitle: "Snow, ornaments and a tree of stars until January 14") {
                    greenToggle(isOn: $state.newYearLook)
                }
                rowDivider
            }

            settingRow(title: "Full Disk Access", subtitle: state.hasFullDiskAccess
                       ? "Granted for deep cache, container and disk scans"
                       : "Grant access in macOS Privacy settings for deep scans") {
                Button(state.hasFullDiskAccess ? "Granted" : "Open System Settings") {
                    ShellRunner.openFullDiskAccessSettings()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(hex: 0x5BE2A2))
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color(hex: 0x45A872).opacity(0.20)))
                .handCursor()
            }

            sectionTitle("Cleaning")
                .padding(.top, 20)

            settingRow(title: "Show AI Tool Cleanup & Care", subtitle: "Find AI tool caches, old versions and unused data in Clean") {
                greenToggle(isOn: $state.showAICleanupMoon)
            }
            rowDivider

            settingRow(title: "Cache removal", subtitle: "Items wait in Trash only while the Trash row is unchecked in Clean") {
                styledCapsuleMenu(title: state.moveCachesToTrash ? "Move to Trash" : "Delete permanently") {
                    Button("Move to Trash") { state.moveCachesToTrash = true }
                    Button("Delete permanently") { state.moveCachesToTrash = false }
                }
            }
            rowDivider

            settingRow(title: "Stale items age", subtitle: "Age threshold for AI sessions, worktrees, and app leftovers") {
                styledCapsuleMenu(title: "\(state.aiAgeFilterDays) days") {
                    ForEach([7, 14, 30, 60, 90], id: \.self) { days in
                        Button("\(days) days") { state.aiAgeFilterDays = days }
                    }
                }
            }
            rowDivider

            settingRow(title: "Project builds age", subtitle: "Age threshold for target, node_modules, .venv and similar") {
                styledCapsuleMenu(title: buildsAge(state.projectBuildsAgeDays)) {
                    ForEach([0, 1, 7, 14, 30, 60, 90], id: \.self) { days in
                        Button(buildsAge(days)) { state.projectBuildsAgeDays = days }
                    }
                }
            }
            rowDivider

            settingRow(title: "Status polling interval", subtitle: "Background telemetry refresh cadence for live hardware metrics") {
                styledCapsuleMenu(title: "\(state.statusIntervalSeconds)s") {
                    Button("1 second") { state.statusIntervalSeconds = 1; state.startStatusStream() }
                    Button("2 seconds") { state.statusIntervalSeconds = 2; state.startStatusStream() }
                    Button("5 seconds") { state.statusIntervalSeconds = 5; state.startStatusStream() }
                }
            }
            rowDivider

            settingRow(title: "Native Swift & Darwin Engine", subtitle: "Powered by direct macOS Darwin, APFS getattrlistbulk, IOKit & Mach APIs — zero external CLI dependencies.") {
                Text("Active · Native Swift")
                    .font(AppTheme.monoFont(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x5BE2A2))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color(hex: 0x45A872).opacity(0.18)))
            }
        }
    }

    private var toolsTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("Keep Screen On")

            settingRow(title: "Keep Screen On", subtitle: "Prevent Mac display and background tasks from sleeping") {
                greenToggle(isOn: Binding(
                    get: { state.keepScreenAwake },
                    set: { _ in state.toggleKeepAwake() }
                ))
            }

            sectionTitle("Clean Screen")
                .padding(.top, 20)

            settingRow(title: "Clean Screen overlay", subtitle: "Lock display to black so you can wipe dust cleanly (Esc to exit)") {
                Button("Launch Clean Screen") {
                    dismiss()
                    state.triggerCleanScreen()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(hex: 0x5BE2A2))
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color(hex: 0x45A872).opacity(0.20)))
                .handCursor()
            }

            sectionTitle("Desktop & Finder")
                .padding(.top, 20)

            settingRow(title: "Hide desktop icons", subtitle: "Hide or show desktop files and widgets cleanly") {
                greenToggle(isOn: Binding(
                    get: { state.desktopIconsHidden },
                    set: { _ in state.toggleHideDesktop() }
                ))
            }
        }
    }

    private var menuBarTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("Display")

            settingRow(title: "Menu bar animation", subtitle: "The spark in the icon twinkles faster under CPU load") {
                HStack(spacing: 8) {
                    Button {
                        state.menuBarAnimationPaused.toggle()
                    } label: {
                        Image(systemName: state.menuBarAnimationPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.white.opacity(0.86))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.white.opacity(0.09)))
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .help(state.menuBarAnimationPaused ? "Resume animation" : "Pause animation")

                    Button {
                        state.menuBarIconFlipped.toggle()
                    } label: {
                        Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                            .font(.system(size: 11))
                            .foregroundStyle(state.menuBarIconFlipped ? Color(hex: 0x5BE2A2) : Color.white.opacity(0.86))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.white.opacity(0.09)))
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                    .help("Flip icon direction")
                }
            }
            rowDivider

            settingRow(title: "Default process sort", subtitle: "Choose initial sort column in the menu bar popover") {
                styledCapsuleMenu(title: state.menuBarSortByCPU ? "% CPU" : "Memory") {
                    Button("Memory") { state.menuBarSortByCPU = false }
                    Button("% CPU") { state.menuBarSortByCPU = true }
                }
            }

            sectionTitle("Status Monitoring")
                .padding(.top, 20)

            settingRow(title: "Live microphone indicator", subtitle: "Highlights the mic icon when an app is capturing audio") {
                greenToggle(isOn: .constant(true))
            }
            rowDivider

            settingRow(title: "Bluetooth accessory rings", subtitle: "Displays MacBook, iPhone and AirPods charge rings in Battery") {
                greenToggle(isOn: .constant(true))
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.54))
            .padding(.bottom, 8)
    }

    private var rowDivider: some View {
        Divider().overlay(Color.white.opacity(0.07))
    }

    private func settingRow<Control: View>(title: String, subtitle: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.52))
            }
            Spacer()
            control()
        }
        .padding(.vertical, 12)
    }

    private func buildsAge(_ days: Int) -> String {
        days == 0 ? "Any age" : days == 1 ? "1 day" : "\(days) days"
    }

    private func greenToggle(isOn: Binding<Bool>) -> some View {
        Toggle("", isOn: isOn)
            .toggleStyle(.switch)
            .tint(Color(hex: 0x4DCB86))
            .controlSize(.small)
            .labelsHidden()
    }

    private func styledCapsuleMenu<Items: View>(title: String, @ViewBuilder items: () -> Items) -> some View {
        Menu {
            items()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.90))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.white.opacity(0.09)))
        .handCursor()
    }

    private func dismiss() {
        withAnimation(.easeInOut(duration: 0.18)) {
            state.showingSettingsModal = false
        }
    }
}
