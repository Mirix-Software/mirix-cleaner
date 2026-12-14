import SwiftUI

struct MainWindowView: View {
    @Bindable var state: AppState
    @Namespace private var navPillNS

    private var palette: PlanetPalette {
        AppTheme.palette(for: state.selectedTab)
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
            .animation(.easeInOut(duration: 0.45), value: state.selectedTab)

            // Main Layout: Floating Top Pill + Active Tab Content
            VStack(spacing: 0) {
                topNavigationBar
                    .padding(.top, 18)
                    .padding(.bottom, 6)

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
                .id(state.selectedTab)
                .transition(.opacity)
                .animation(.easeInOut(duration: 0.22), value: state.selectedTab)
            }
            .ignoresSafeArea(.container, edges: .top)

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
            if state.showingUpdateModal {
                UpdateModalView(state: state)
                    .transition(.opacity)
                    .zIndex(32)
            }
        }
        .frame(minWidth: 920, idealWidth: 1101, minHeight: 610, idealHeight: 864)
        .animation(.easeInOut(duration: 0.24), value: state.showingAICleanup)
        .animation(.easeInOut(duration: 0.20), value: state.showingNetworkPanel)
        .animation(.easeInOut(duration: 0.18), value: state.inspectedProcess != nil)
        .animation(.easeInOut(duration: 0.20), value: state.showingAboutModal)
        .animation(.easeInOut(duration: 0.20), value: state.showingSettingsModal)
        .animation(.easeInOut(duration: 0.20), value: state.showingUpdateModal)
        .onAppear {
            state.startOnLaunch()
        }
    }

    private var topNavigationBar: some View {
        HStack {
            Spacer()

            HStack(spacing: 4) {
                // App Emblem Button (opens Mole-exact Quick Tools dropdown menu!)
                Button {
                    state.showingQuickToolsMenu.toggle()
                } label: {
                    MirixEmblemView(size: 28)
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

            Spacer()
        }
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
            dropdownItem(icon: "arrow.clockwise", title: "Check for Updates") {
                state.showingQuickToolsMenu = false
                state.checkForAppUpdates()
            }
            dropdownItem(icon: "info.circle", title: "About Mirix Cleaner") {
                state.showingQuickToolsMenu = false
                withAnimation(.easeInOut(duration: 0.20)) {
                    state.showingAboutModal = true
                }
            }
        }
        .padding(8)
        .frame(width: 238)
        .background(Color(hex: 0x2B241B))
    }

    private func dropdownItem(icon: String, title: String, isActive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon)
                    .font(.system(size: 12.5))
                    .foregroundStyle(isActive ? Color(hex: 0x5BE2A2) : Color.white.opacity(0.72))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isActive ? Color(hex: 0x5BE2A2) : Color.white.opacity(0.90))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer()
                if isActive {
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
