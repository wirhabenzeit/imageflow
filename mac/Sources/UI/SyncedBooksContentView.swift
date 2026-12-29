import CoreGraphics
import ImageFlowSyncSetup
import Observation
import SwiftUI

/// Observable state for the Synced Books list window/sheet, shared between macOS and iPadOS.
@MainActor @Observable
public final class SyncedBooksState {
    public struct Row: Identifiable {
        public let id: String
        public let row: SyncedBookRow
        public let cover: CGImage?
        public let storageText: String
        public let storageDetail: String?

        public init(row: SyncedBookRow, cover: CGImage?, storageText: String, storageDetail: String?) {
            (self.id, self.row, self.cover, self.storageText, self.storageDetail) = (row.id, row, cover, storageText, storageDetail)
        }
    }

    public var place = "Sync is off"
    public var summary = ""
    public var emptyMessage = ""
    public var storageFooter = ""
    public var canCleanUp = false
    public var rows: [Row] = []
    public var selectedRowID: String?

    @ObservationIgnored public var onShowSettings: (() -> Void)?
    @ObservationIgnored public var onCleanUp: (() -> Void)?
    @ObservationIgnored public var onPerform: ((SyncedBookRow.Action, String) -> Void)?

    public init() {}

    public func toggleSync(for row: SyncedBookRow) {
        let candidates: [SyncedBookRow.Action] = row.isOn == true ? [.stop] : [.start, .syncAgain]
        for action in candidates where row.actions.contains(action) {
            onPerform?(action, row.id)
            return
        }
    }
}

extension PlatformCapabilities { func syncBook(_ title: String) -> String { "Sync “\(title)” on \(deviceName)" } }

/// Cross-platform SwiftUI view listing synced books on this device and in remote storage.
public struct SyncedBooksContentView: View {
    @Bindable public var state: SyncedBooksState
    @Environment(\.platformCapabilities) private var platform
    public init(state: SyncedBooksState) { self.state = state }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.place)
                        .font(.headline)
                    if !state.summary.isEmpty {
                        Text(state.summary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Button("Sync Settings…") { state.onShowSettings?() }
            }
            .padding(.top, 12)
            .padding(.bottom, 10)
            .padding(.horizontal, 16)

            Divider()

            ZStack {
                if state.rows.isEmpty {
                    Text(state.emptyMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(state.rows, selection: $state.selectedRowID) { entry in
                        rowView(entry)
                            .tag(entry.id)
                            .contentShape(.rect)
                            .onTapGesture(count: 2) { state.onPerform?(.open, entry.id) }
                    }
                    .listStyle(.inset)
                    .accessibilityLabel("Synced books")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack(alignment: .center) {
                Text(state.storageFooter)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("Clean Up…") { state.onCleanUp?() }
                    .disabled(!state.canCleanUp)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 16)
        }
        .frame(minWidth: 620, minHeight: 280)
    }

    private func rowView(_ entry: SyncedBooksState.Row) -> some View {
        let row = entry.row
        return HStack(spacing: 12) {
            Group {
                if let cover = entry.cover {
                    Image(decorative: cover, scale: 1)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "book.closed")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 44, height: 36)

            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(row.folder?.path ?? "")
                Text(row.place)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

            Text(entry.storageText)
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .trailing)
                .help(entry.storageDetail ?? "")

            HStack(spacing: 8) {
                Text(row.status)
                    .font(.footnote)
                    .foregroundStyle(row.needsUser ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if let first = row.actions.first, [.download, .cancelDownload, .resolve, .syncAgain].contains(first) {
                    Button(first == .cancelDownload ? "Cancel" : first == .resolve ? "Resolve…" : first.rawValue) {
                        state.onPerform?(first, row.id)
                    }
                    .controlSize(.small)
                }
            }
            .frame(minWidth: 160, maxWidth: 210, alignment: .leading)

            Group {
                if let isOn = row.isOn {
                    Toggle(platform.syncBook(row.title), isOn: Binding { isOn } set: { _ in state.toggleSync(for: row) })
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .accessibilityLabel(platform.syncBook(row.title))
                } else {
                    Color.clear.frame(width: 32, height: 1)
                }
            }
            .frame(width: 42)

            Group {
                if !row.actions.isEmpty {
                    Menu {
                        ForEach(row.actions, id: \.rawValue) { action in
                            if action == .delete || action == .open { Divider() }
                            Button(action.rawValue) { state.onPerform?(action, row.id) }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.secondary)
                    }
                    .borderlessMenuChrome()
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("More actions for “\(row.title)”")
                } else {
                    Color.clear.frame(width: 24, height: 1)
                }
            }
            .frame(width: 28)
        }
        .padding(.vertical, 2)
    }
}
