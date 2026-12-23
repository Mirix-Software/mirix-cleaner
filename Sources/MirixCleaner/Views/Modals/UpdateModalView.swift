import SwiftUI
import AppKit

/// Holds the updater sheet. It is a separate view so download progress re-renders only the sheet, and it passes the
/// update state by value so a closing sheet keeps its last content instead of jumping back to "Checking for Updates".
struct UpdateModalLayer: View {
    @Bindable var state: AppState

    var body: some View {
        ZStack {
            if state.showingUpdateModal {
                UpdateModalView(state: state, updateState: state.updateState)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.20), value: state.showingUpdateModal)
    }
}

/// Frosted dark GitHub Releases updater sheet matching Mirix Cleaner's About & Settings modals.
struct UpdateModalView: View {
    @Bindable var state: AppState
    let updateState: AppUpdateState

    var body: some View {
        ZStack {
            Color.black.opacity(0.46)
                .ignoresSafeArea()
                .onTapGesture {
                    if canDismiss { state.dismissUpdateModal() }
                }

            ZStack(alignment: .topTrailing) {
                VStack(alignment: .leading, spacing: 20) {
                    // Header: App Emblem + Title + Version pill
                    HStack(alignment: .center, spacing: 16) {
                        MirixEmblemView(size: 56)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(headerTitle)
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(Color.white)

                            Text(headerSubtitle)
                                .font(.system(size: 12.5))
                                .monospacedDigit()
                                .foregroundStyle(Color.white.opacity(0.62))
                        }
                        .id(updateState.stage)
                        .transition(.phaseSwap)
                    }
                    .padding(.trailing, 34)

                    bodyContent
                        .id(updateState.stage)
                        .transition(.phaseSwap)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 26)

                if canDismiss {
                    DismissCircleButton { state.dismissUpdateModal() }
                        .padding(16)
                        .transition(.opacity)
                }
            }
            .frame(width: 464)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x393E48).opacity(0.97), Color(hex: 0x262932).opacity(0.98)],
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
            .geometryGroup()
            .animation(.spring(response: 0.34, dampingFraction: 0.88), value: updateState.stage)
            .onExitCommand {
                if canDismiss { state.dismissUpdateModal() }
            }
        }
    }

    private var canDismiss: Bool {
        if case .installing = updateState { return false }
        return true
    }

    private var headerTitle: String {
        switch updateState {
        case .idle, .checking:
            return "Checking for Updates"
        case .upToDate:
            return "You're Up to Date"
        case .available:
            return "Update Available"
        case .downloading(let version, _, _, _):
            return "Downloading v\(version)"
        case .installing(let version):
            return "Installing v\(version)"
        case .failed:
            return "Update Failed"
        }
    }

    private var headerSubtitle: String {
        switch updateState {
        case .idle, .checking:
            return "Current version v\(AppUpdateService.currentVersion)"
        case .upToDate(let current, _, _):
            return "Mirix Cleaner v\(current) is the latest release"
        case .available(let info):
            return "v\(AppUpdateService.currentVersion) → v\(info.version)"
        case .downloading(_, _, let downloaded, let total):
            if total > 0 {
                return "\(ByteFormatter.format(downloaded)) of \(ByteFormatter.format(total))"
            }
            return "\(ByteFormatter.format(downloaded)) downloaded"
        case .installing:
            return "Verifying signature and app bundle..."
        case .failed:
            return "Current version v\(AppUpdateService.currentVersion)"
        }
    }

    @ViewBuilder
    private var bodyContent: some View {
        switch updateState {
        case .idle, .checking:
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                Text("Contacting GitHub Releases...")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.76))
                Spacer()
            }
            .padding(.vertical, 12)

        case .upToDate(_, let latest, let releaseURL):
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Color(hex: 0x5BE2A2))
                    Text("Latest published release is v\(latest). Native Swift engine updates automatically with each app release.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(hex: 0x45A872).opacity(0.14)))

                HStack(spacing: 10) {
                    secondaryButton("View on GitHub") {
                        NSWorkspace.shared.open(releaseURL)
                    }
                    Spacer()
                    PrimaryPillButton(title: "Done", minWidth: 112, height: 36) {
                        state.dismissUpdateModal()
                    }
                }
            }

        case .available(let info):
            VStack(alignment: .leading, spacing: 16) {
                let notes = ReleaseNotesView(notes: ReleaseNotes(markdown: info.notes))
                // As high as the text, 170 points at most.
                notes.hidden()
                    .frame(maxHeight: 170, alignment: .top)
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay { ScrollView { notes } }
                    .padding(13)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.black.opacity(0.22))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                            )
                    )

                HStack(spacing: 10) {
                    secondaryButton("GitHub Release") {
                        NSWorkspace.shared.open(info.releaseURL)
                    }
                    Spacer()
                    secondaryButton("Later") {
                        state.dismissUpdateModal()
                    }
                    PrimaryPillButton(
                        title: info.zipAssetURL != nil ? "Download & Install" : "Download",
                        minWidth: 152,
                        height: 36
                    ) {
                        if info.zipAssetURL != nil {
                            state.downloadAndInstallAppUpdate(info)
                        } else {
                            NSWorkspace.shared.open(info.dmgAssetURL ?? info.releaseURL)
                            state.dismissUpdateModal()
                        }
                    }
                }
            }

        case .downloading(_, let progress, _, _):
            VStack(alignment: .leading, spacing: 14) {
                GlideProgressBar(value: progress, tint: Color(hex: 0x5BE2A2))

                HStack {
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(AppTheme.monoFont(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.76))
                    Spacer()
                    secondaryButton("Cancel") {
                        state.cancelAppUpdateDownload()
                    }
                }
            }
            .padding(.top, 4)

        case .installing:
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                    .tint(Color(hex: 0x5BE2A2))
                Text("Replacing Mirix Cleaner.app and relaunching automatically...")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.80))
                Spacer()
            }
            .padding(.vertical, 12)

        case .failed(let message, let releasesURL):
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color(hex: 0xF5B942))
                    Text(message)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(hex: 0xF5B942).opacity(0.12)))

                HStack(spacing: 10) {
                    secondaryButton("Open Releases") {
                        NSWorkspace.shared.open(releasesURL)
                    }
                    Spacer()
                    PrimaryPillButton(title: "Retry", minWidth: 104, height: 36) {
                        state.checkForAppUpdates()
                    }
                }
            }
        }
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 12.5, weight: .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(Color.white.opacity(0.82))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.09))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            )
            .handCursor()
    }
}

private struct ReleaseNotesView: View {
    let notes: ReleaseNotes

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(notes.blocks) { block in
                switch block.kind {
                case .heading:
                    Text(block.text)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.top, block.id == 0 ? 0 : 6)
                case .paragraph:
                    Text(block.text)
                case .item(let mark):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(mark)
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.52))
                        Text(block.text)
                    }
                case .code:
                    Text(block.text)
                        .font(AppTheme.monoFont(size: 11.5))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.07)))
                }
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(Color.white.opacity(0.80))
        .lineSpacing(4)
        .tint(Color(hex: 0x5BE2A2))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
