import SwiftUI

struct MainWindowView: View {
    /// Coordinates of the screen below the navigation bar.
    static let screenSpace = "screen"
    /// Between the navigation bar and the screen below it
    static let navigationBarGap: CGFloat = 6
    private static let headerHeight: CGFloat = 64

    @Bindable var state: AppState
    @Namespace private var navPillNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var newYearScene = NewYearScene()
    @State private var snowShelters: [CGRect] = []

    private var palette: PlanetPalette {
        AppTheme.palette(for: state.selectedTab)
    }

    private var snowPace: SnowfallView.Pace {
        guard state.isMainWindowVisible else { return .paused }
        guard !reduceMotion else { return .still }
        return state.isMainWindowFocused ? .calm : .drowsy
    }

    /// A screen with one planet in the middle has room for snow, unlike the lists.
    private var showsPlanetScreen: Bool {
        switch (state.selectedTab, state.cleanPhase, state.optimizePhase) {
        case (.clean, .reviewing, _), (.optimize, _, .reviewing): false
        case (.clean, _, _), (.optimize, _, _): true
        default: false
        }
    }

    /// These lie over the whole window, unlike the panel of the network.
    private var showsModal: Bool {
        state.showingAICleanup || state.inspectedProcess != nil || state.showingAboutModal || state.showingSettingsModal || state.showingUpdateModal
    }

    var body: some View {
        ZStack {
            // Smooth morphing planetary atmospheric background
            LinearGradient(
                colors: [palette.topBackground, palette.bottomBackground],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .movesInactiveWindow()
            .animation(.easeInOut(duration: 0.45), value: state.selectedTab)

            if state.showsNewYearLook {
                SnowfallView(
                    scene: newYearScene,
                    pace: snowPace,
                    meltingLine: showsPlanetScreen ? nil : Self.headerHeight,
                    shelters: snowShelters,
                    isCovered: showsModal
                )
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }

            // Main Layout: Floating Top Pill + Active Tab Content
            VStack(spacing: 0) {
                topNavigationBar
                    .padding(.top, 18)
                    .padding(.bottom, Self.navigationBarGap)

                ZStack {
                    switch state.selectedTab {
                    case .clean:
                        CleanView(state: state)
                    case .apps:
                        AppsView(state: state)
                    case .optimize:
                        OptimizeView(state: state)
                    case .analyze:
                        AnalyzeView(state: state)
                    case .status:
                        StatusView(state: state)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .coordinateSpace(.named(Self.screenSpace))
                .id(state.selectedTab)
                .transition(.opacity)
                .animation(.easeInOut(duration: 0.22), value: state.selectedTab)
            }
            .ignoresSafeArea(.container, edges: .top)

            // Floating in-app update notification toast (below overlays/modals)
            if state.shouldShowUpdateToast,
               let release = state.availableUpdate,
               !state.showingAICleanup,
               !state.showingNetworkPanel {
                VStack {
                    HStack {
                        Spacer()
                        UpdateToastCard(
                            release: release,
                            onUpdate: { state.presentAvailableUpdate() },
                            onDismiss: { state.dismissUpdateToast() }
                        )
                    }
                    Spacer()
                }
                .padding(.top, 64)
                .padding(.trailing, 24)
                .ignoresSafeArea(.container, edges: .top)
                .zIndex(18)
                .transition(
                    .asymmetric(
                        insertion: .opacity
                            .combined(with: .move(edge: .top))
                            .combined(with: .scale(scale: 0.96, anchor: .topTrailing)),
                        removal: .opacity
                            .combined(with: .scale(scale: 0.94, anchor: .topTrailing))
                    )
                )
            }

            // Full-bleed AI Cleanup & Care overlay (opened from Moon icon or Quick Tools)
            if state.showingAICleanup {
                AICleanupView(state: state)
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
                    .zIndex(20)
            }

            // Floating Network & Speed Test panel
            if state.showingNetworkPanel {
                NetworkMonitorPanel(state: state)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
                    .zIndex(24)
            }

            // Process Detail Inspector modal (opened on process row click or "Why is this running?")
            if let inspected = state.inspectedProcess {
                ProcessInspectorModal(state: state, detail: inspected)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    .zIndex(25)
            }

            // Pure About / Solar System Lore modal
            if state.showingAboutModal {
                AboutModalView(state: state)
                    .transition(.opacity)
                    .zIndex(30)
            }

            // 3-Tab Settings modal (General | Tools | Menu Bar)
            if state.showingSettingsModal {
                SettingsModalView(state: state)
                    .transition(.opacity)
                    .zIndex(31)
            }

            // GitHub Releases Self-Update modal
            UpdateModalLayer(state: state)
                .zIndex(32)
        }
        .frame(minWidth: 920, idealWidth: 1101, minHeight: 610, idealHeight: 864)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: state.shouldShowUpdateToast)
        .animation(.easeInOut(duration: 0.24), value: state.showingAICleanup)
        .animation(.easeInOut(duration: 0.20), value: state.showingNetworkPanel)
        .animation(.easeInOut(duration: 0.18), value: state.inspectedProcess != nil)
        .animation(.easeInOut(duration: 0.20), value: state.showingAboutModal)
        .animation(.easeInOut(duration: 0.20), value: state.showingSettingsModal)
        .animation(.easeInOut(duration: 0.4), value: state.showsNewYearLook)
        .environment(\.newYearLook, state.showsNewYearLook)
        .environment(\.newYearScene, newYearScene)
        .onPreferenceChange(SnowShelterKey.self) { snowShelters = $0 }
        .actsAsWindowFrame(headerHeight: Self.headerHeight)
        .onAppear {
            state.refreshNewYearSeason()
            state.startOnLaunch()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            state.refreshNewYearSeason()
        }
    }

    private var topNavigationBar: some View {
        ZStack {
            // Layer 1: Centered 5-tab capsule (never shifts when trailing update pill toggles)
            HStack(spacing: 4) {
                // App Emblem Button (opens Mole-exact Quick Tools dropdown menu!)
                Button {
                    state.showingQuickToolsMenu.toggle()
                } label: {
                    MonochromeEmblemView(size: 28)
                        .padding(.leading, 4)
                        .padding(.trailing, 6)
                }
                .buttonStyle(.plain)
                .handCursor()
                .help("Quick Tools, Settings & About")
                .popover(isPresented: $state.showingQuickToolsMenu, arrowEdge: .bottom) {
                    quickToolsDropdown
                }

                ForEach(NavigationTab.allCases) { tab in
                    let isSelected = state.selectedTab == tab
                    Button {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            state.selectedTab = tab
                        }
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color(hex: 0x15161A) : Color.white.opacity(0.72))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(Color.white)
                                        .shadow(color: Color.white.opacity(0.16), radius: 8)
                                        .matchedGeometryEffect(id: "activeNavPill", in: navPillNS)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .handCursor()
                }
            }
            .padding(5)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.065))
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
                    )
            )
            .overlay(alignment: .top) {
                if state.showsNewYearLook {
                    SnowCap.bar
                        .transition(.opacity)
                }
            }
            .sheltersFromSnow()

            // Layer 2: Trailing update indicator pill
            HStack {
                Spacer()
                if let release = state.availableUpdate {
                    TopBarUpdatePill(version: release.version, isWindowVisible: state.isMainWindowVisible) {
                        state.presentAvailableUpdate()
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .trailing)))
                }
            }
            .padding(.trailing, 24)
        }
        .frame(maxWidth: .infinity)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: state.availableUpdate?.version)
    }

    /// Exact replica of Mole's top-left emblem Quick Tools dropdown menu.
    private var quickToolsDropdown: some View {
        VStack(alignment: .leading, spacing: 2) {
            dropdownItem(icon: "cup.and.saucer", title: "Keep Screen On", isActive: state.keepScreenAwake) {
                state.showingQuickToolsMenu = false
                state.toggleKeepAwake()
            }
            dropdownItem(icon: "paintbrush", title: "Clean Screen") {
                state.showingQuickToolsMenu = false
                state.triggerCleanScreen()
            }
            dropdownItem(icon: "fanblades", title: "Fan Cooling", isActive: state.selectedFanPreset != .auto) {
                state.showingQuickToolsMenu = false
                withAnimation(.easeInOut(duration: 0.22)) {
                    state.selectedTab = .status
                }
            }
            dropdownItem(icon: "macwindow", title: "Hide Desktop", isActive: state.desktopIconsHidden) {
                state.showingQuickToolsMenu = false
                state.toggleHideDesktop()
            }

            Divider().overlay(Color.white.opacity(0.09)).padding(.vertical, 5)

            dropdownItem(icon: "gauge.with.dots.needle.33percent", title: "Network & Speed Test", isActive: state.showingNetworkPanel) {
                state.showingQuickToolsMenu = false
                withAnimation(.easeInOut(duration: 0.20)) {
                    state.showingNetworkPanel.toggle()
                }
            }
            dropdownItem(icon: "moon", title: "AI Tool Cleanup") {
                state.showingQuickToolsMenu = false
                state.openAICleanup()
            }
            dropdownItem(icon: "stethoscope", title: "Run Doctor") {
                state.showingQuickToolsMenu = false
                withAnimation(.easeInOut(duration: 0.22)) {
                    state.selectedTab = .optimize
                }
                Task { await state.previewOptimizeTasks() }
            }

            Divider().overlay(Color.white.opacity(0.09)).padding(.vertical, 5)

            dropdownItem(icon: "gearshape", title: "Settings") {
                state.showingQuickToolsMenu = false
                state.settingsTab = .general
                withAnimation(.easeInOut(duration: 0.20)) {
                    state.showingSettingsModal = true
                }
            }
            dropdownItem(
                icon: state.availableUpdate != nil ? "arrow.down.circle" : "arrow.clockwise",
                title: "Check for Updates",
                badge: state.availableUpdate.map { "v\($0.version)" }
            ) {
                state.showingQuickToolsMenu = false
                if state.availableUpdate != nil {
                    state.presentAvailableUpdate()
                } else {
                    state.checkForAppUpdates()
                }
            }
            dropdownItem(icon: "info.circle", title: "About Mirix Cleaner") {
                state.showingQuickToolsMenu = false
                withAnimation(.easeInOut(duration: 0.20)) {
                    state.showingAboutModal = true
                }
            }
        }
        .padding(8)
        .frame(width: 256)
        .background(Color(hex: 0x2B241B))
    }

    private func dropdownItem(
        icon: String,
        title: String,
        isActive: Bool = false,
        badge: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let hasBadge = badge != nil
        return Button(action: action) {
            HStack(spacing: 0) {
                HStack(spacing: 11) {
                    Image(systemName: icon)
                        .font(.system(size: 12.5))
                        .foregroundStyle((isActive || hasBadge) ? Color(hex: 0x5BE2A2) : Color.white.opacity(0.72))
                        .frame(width: 16)
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isActive ? Color(hex: 0x5BE2A2) : Color.white.opacity(hasBadge ? 0.94 : 0.90))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 8)
                if let badge {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(Color(hex: 0x5BE2A2))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule()
                                .fill(Color(hex: 0x5BE2A2).opacity(0.15))
                                .overlay(
                                    Capsule()
                                        .strokeBorder(Color(hex: 0x5BE2A2).opacity(0.32), lineWidth: 0.75)
                                )
                        )
                } else if isActive {
                    Circle()
                        .fill(Color(hex: 0x5BE2A2))
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handCursor()
    }
}

private struct TopBarUpdatePill: View {
    let version: String
    let isWindowVisible: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var isHovering = false
    @State private var isPulsing = false

    private var shouldPulse: Bool {
        !reduceMotion && isWindowVisible && controlActiveState != .inactive
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                ZStack {
                    if shouldPulse {
                        Circle()
                            .stroke(Color(hex: 0x5BE2A2), lineWidth: 1)
                            .frame(width: 6, height: 6)
                            .scaleEffect(isPulsing ? 2.15 : 1.0)
                            .opacity(isPulsing ? 0.0 : 0.55)
                    }
                    Circle()
                        .fill(Color(hex: 0x5BE2A2))
                        .frame(width: 6, height: 6)
                        .shadow(color: shouldPulse ? .clear : Color(hex: 0x5BE2A2).opacity(0.65), radius: shouldPulse ? 0 : 3)
                }
                .frame(width: 8, height: 8)
                .onDisappear {
                    isPulsing = false
                }
                .task(id: shouldPulse) {
                    isPulsing = false
                    guard shouldPulse else { return }
                    try? await Task.sleep(nanoseconds: 30_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 2.6).repeatForever(autoreverses: false)) {
                        isPulsing = true
                    }
                }

                HStack(spacing: 5) {
                    Text("Update")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(isHovering ? 0.98 : 0.90))
                    Text("v\(version)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color(hex: 0x5BE2A2))
                }
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.leading, 10)
            .padding(.trailing, 11)
            .frame(height: 30)
            .background(
                ZStack {
                    Capsule()
                        .fill(Color(hex: 0x121A18).opacity(isHovering ? 0.56 : 0.44))
                    Capsule()
                        .fill(Color(hex: 0x5BE2A2).opacity(isHovering ? 0.18 : 0.10))
                }
                .overlay(
                    Capsule()
                        .strokeBorder(Color(hex: 0x5BE2A2).opacity(isHovering ? 0.52 : 0.28), lineWidth: 1)
                )
                .shadow(
                    color: Color(hex: 0x5BE2A2).opacity(isHovering ? 0.22 : 0.10),
                    radius: isHovering ? 12 : 8,
                    y: 2
                )
            )
            .contentShape(Capsule())
            .scaleEffect(isHovering ? 1.02 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.80), value: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering in isHovering = hovering }
        .handCursor()
        .help("Mirix Cleaner v\(version) is available. Click to update.")
    }
}

private struct UpdateToastCard: View {
    let release: AppReleaseInfo
    let onUpdate: () -> Void
    let onDismiss: () -> Void

    @State private var isHoveringClose = false
    @State private var isHoveringLater = false
    @State private var isHoveringUpdate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                MirixEmblemView(size: 32)
                    .overlay(
                        Circle()
                            .strokeBorder(Color(hex: 0x5BE2A2).opacity(0.24), lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text("Update Available")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white)
                    Text("v\(release.version) is ready to install")
                        .font(.system(size: 11.5, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.64))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(isHoveringClose ? 0.92 : 0.60))
                        .frame(width: 22, height: 22)
                        .background(
                            Circle()
                                .fill(Color.white.opacity(isHoveringClose ? 0.14 : 0.08))
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white.opacity(isHoveringClose ? 0.16 : 0.09), lineWidth: 0.75)
                                )
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in isHoveringClose = hovering }
                .handCursor()
                .help("Dismiss notification")
            }

            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Text("v\(AppUpdateService.currentVersion)")
                        .foregroundStyle(Color.white.opacity(0.42))
                    Image(systemName: "arrow.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x5BE2A2).opacity(0.85))
                    Text("v\(release.version)")
                        .foregroundStyle(Color(hex: 0x5BE2A2))
                }
                .font(AppTheme.monoFont(size: 10.5, weight: .medium))
                .lineLimit(1)

                Spacer(minLength: 6)

                Button(action: onDismiss) {
                    Text("Later")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(Color.white.opacity(isHoveringLater ? 0.94 : 0.78))
                        .padding(.horizontal, 11)
                        .frame(height: 26)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(isHoveringLater ? 0.12 : 0.07))
                                .overlay(
                                    Capsule()
                                        .strokeBorder(Color.white.opacity(isHoveringLater ? 0.18 : 0.11), lineWidth: 0.85)
                                )
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovering in isHoveringLater = hovering }
                .handCursor()

                Button(action: onUpdate) {
                    Text("Update")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(Color(hex: 0x0E1612))
                        .padding(.horizontal, 13)
                        .frame(height: 26)
                        .background(
                            Capsule()
                                .fill(Color(hex: 0x5BE2A2).opacity(isHoveringUpdate ? 0.94 : 1.0))
                                .shadow(
                                    color: Color(hex: 0x5BE2A2).opacity(isHoveringUpdate ? 0.34 : 0.18),
                                    radius: isHoveringUpdate ? 10 : 6,
                                    y: 1
                                )
                        )
                        .contentShape(Capsule())
                        .scaleEffect(isHoveringUpdate ? 1.025 : 1.0)
                        .animation(.spring(response: 0.22, dampingFraction: 0.80), value: isHoveringUpdate)
                }
                .buttonStyle(.plain)
                .onHover { hovering in isHoveringUpdate = hovering }
                .handCursor()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 312)
        .background(
            ZStack {
                LinearGradient(
                    colors: [Color(hex: 0x393E48), Color(hex: 0x262932)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                RadialGradient(
                    colors: [Color(hex: 0x5BE2A2).opacity(0.07), .clear],
                    center: .topLeading,
                    startRadius: 0,
                    endRadius: 210
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.42), radius: 22, y: 10)
        )
    }
}
