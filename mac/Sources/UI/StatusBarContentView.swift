import ImageFlowSyncSetup
import SwiftUI

extension PlatformCapabilities { var stopSyncing: String { "Stop Syncing on \(capitalizedDeviceName)…" } }

/// The book window's bottom status bar in cross-platform SwiftUI, driven by `BookChromeState`:
/// asset-panel toggle, spinner or task progress, status line, book-check badge, spread position,
/// edit-location notice and sync status.
public struct StatusBarContentView: View {
    public static let barHeight: CGFloat = 26

    public let chrome: BookChromeState
    @Environment(\.platformCapabilities) private var platform
    private let spaceName = "imageflow.statusBar"

    public init(chrome: BookChromeState) { self.chrome = chrome }

    public var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                leading
                Spacer(minLength: 0)
                trailing
            }
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: Self.barHeight)
        .background(statusBackground)
        .coordinateSpace(name: spaceName)
    }

    private var statusBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }

    private var leading: some View {
        HStack(spacing: 6) {
            Button { chrome.onToggleAssets() } label: {
                Label("Assets", systemImage: "rectangle.bottomthird.inset.filled")
                    .labelStyle(.titleAndIcon)
                    .font(.footnote)
                    .foregroundStyle(chrome.assetsVisible ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .help(chrome.assetsTooltip)
            .accessibilityLabel("Assets")
            .accessibilityValue(chrome.assetsMode.title)
            .contextMenu {
                ForEach(PanelMode.allCases, id: \.self) { mode in
                    Button { chrome.onChooseAssetsMode(mode) } label: {
                        if chrome.assetsMode == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            }
            .measure(in: spaceName) { chrome.statusGeometry.assetsToggle = $0 }
            .padding(.trailing, 4)

            Divider()
                .frame(height: 14)
                .padding(.trailing, 4)

            if chrome.showsSpinner {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                    .frame(width: 16, height: 16)
                    .measure(in: spaceName) { chrome.statusGeometry.spinner = $0 }
            }

            if let task = chrome.activeTask {
                Group {
                    if task.isCounted, let total = task.total, total > 0 {
                        ProgressView(value: Double(min(task.done ?? 0, total)), total: Double(total))
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                }
                .controlSize(.small)
                .frame(width: 90)

                if task.isCounted {
                    Text(task.countText)
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }

            Text(chrome.displayedStatus)
                .font(.footnote)
                .foregroundStyle(chrome.problem == nil ? Color.primary : Color.red)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(chrome.problem ?? "")
                .measure(in: spaceName) { chrome.statusGeometry.statusField = $0 }

            if chrome.activeTask?.canCancel == true {
                Button { chrome.onCancelTask() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Cancel export")
                .accessibilityLabel("Cancel")
            }
        }
    }

    private var trailing: some View {
        HStack(spacing: 14) {
            if let badge = chrome.checkBadge {
                Button { chrome.onShowFindings() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: badge.symbol)
                            .font(.caption)
                            .foregroundStyle(badgeTint(badge))
                        Text(badge.text)
                            .font(.footnote)
                            .foregroundStyle(badge.errorCount > 0 || badge.warningCount > 0 ? Color.primary : Color.secondary)
                    }
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .disabled(!badge.hasReport)
                .help(badge.tooltip)
                .measure(in: spaceName) { chrome.statusGeometry.badge = $0 }
            }

            if chrome.isClosedToEditing {
                Button { chrome.onConvert() } label: {
                    Text(BookChromeState.closedToEditing)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .help("This book is kept in the format of ImageFlow 1.1, as you chose. Click to convert it.")
            }

            if !chrome.spreadPosition.isEmpty {
                Text(chrome.spreadPosition)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }

            if !chrome.editNotice.isEmpty {
                Text(chrome.editNotice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            if platform.supportsAgents, let agents = chrome.agents {
                Button { chrome.onShowAgents() } label: {
                    Image(systemName: "sparkles")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .overlay(alignment: .topTrailing) {
                            if !agents.isEmpty { Circle().fill(.green).frame(width: 6, height: 6).offset(x: 3, y: -2) }
                        }
                }
                .buttonStyle(.plain)
                .help(chrome.agentsTooltip)
                .accessibilityLabel(chrome.agentsTooltip)
            }

            if let sync = chrome.syncWords {
                HStack(spacing: 6) {
                    if let transfer = sync.transfer {
                        Text("\(transfer.text) \(transfer.done)/\(transfer.total)")
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        if transfer.canCancel {
                            Button { chrome.onCancelTransfer() } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Cancel the download of originals")
                            .accessibilityLabel("Cancel")
                        }
                    }
                    if sync.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                            .frame(width: 16, height: 16)
                    }
                    Button { chrome.onClickSync() } label: {
                        Text(sync.label)
                            .font(.footnote)
                            .foregroundStyle(sync.tone == .attention ? Color.orange : Color.secondary)
                            .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .help(sync.detail)
                    .accessibilityLabel(sync.label + ". " + sync.detail)
                    .contextMenu {
                        Button("Manage Synced Books…") { chrome.onManageSyncedBooks() }
                        Button("Sync Settings…") { chrome.onShowSyncSettings() }
                        Divider()
                        Button(platform.stopSyncing) { chrome.onStopSyncing() }
                    }
                }
            }
        }
    }

    private func badgeTint(_ badge: BookChromeState.CheckBadge) -> Color {
        if !badge.hasReport { return .secondary }
        if badge.errorCount > 0 { return .red }
        if badge.warningCount > 0 || badge.isErrorState { return .orange }
        return .secondary
    }
}

private extension View {
    func measure(in coordinateSpace: String, action: @escaping (CGRect) -> Void) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(coordinateSpace)) } action: { action($0) }
    }
}
