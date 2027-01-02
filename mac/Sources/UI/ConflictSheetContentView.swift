import ImageFlowBookCore
import ImageFlowSync
import ImageFlowSyncSetup
import Observation
import SwiftUI

/// What the sheet calls the two sides.
extension PlatformCapabilities {
    /// For an iPad the other one may be a Mac.
    private var otherDevice: String { "other " + devicesName.dropLast() }
    public var otherSide: String { otherDevice.capitalized }
    public var keepThisEverywhere: String { "Keep \(capitalizedDeviceName) Everywhere" }
    public var useOtherEverywhere: String { "Use \(otherSide) Everywhere" }
    public var keepsBackup: String { "Also save a backup copy of \(deviceName)’s version" }
    var keepBothHelp: String { "Saves \(deviceName)’s version as a book of its own beside this one, and goes on with the \(otherDevice)’s version here." }
}

/// Observable state for resolving sync conflicts, shared between macOS and iPadOS.
@MainActor @Observable
public final class ConflictSheetState {
    public var choices: ConflictChoices
    public var isNew: Bool
    public var selectedVersionID: String?
    /// How the places of the conflicts are called; nil while that is not known, and they have the names of the merge.
    public var names: ConflictNames?

    @ObservationIgnored public let platform: PlatformCapabilities
    @ObservationIgnored public var onFinish: ((ConflictAnswer?) -> Void)?

    public init(_ choices: ConflictChoices, isNew: Bool, platform: PlatformCapabilities = .current) {
        self.platform = platform
        self.choices = choices
        self.isNew = isNew
        selectedVersionID = ConflictWords(choices.divergence, isNew: isNew).versions.first?.id
    }

    public var words: ConflictWords { ConflictWords(choices.divergence, isNew: isNew) }

    public func show(_ divergence: SyncDivergence) {
        guard divergence.id != choices.divergence.id else { return }
        isNew = isNew || !choices.decides(divergence)
        choices = choices.carried(to: divergence)
        let versions = words.versions
        if selectedVersionID == nil || !versions.contains(where: { $0.id == selectedVersionID }) {
            selectedVersionID = versions.first?.id
        }
    }

    public func location(of conflict: MergeConflict) -> String { names?.location(of: conflict) ?? conflict.location }
    public func summary(_ conflict: MergeConflict, _ side: MergeSide) -> String { names?.summary(conflict, side) ?? (side == .local ? conflict.localSummary : conflict.remoteSummary) }

    public func choose(_ side: MergeSide, for conflictID: String) {
        choices.choose(side, for: conflictID)
    }

    public func chooseEverywhere(_ side: MergeSide) {
        choices.choose(side)
    }

    public func merge() { onFinish?(.merge(choices)) }
    public func keepBoth() { onFinish?(.keepBoth(goingOnWith: selectedVersionID)) }
    public func cancel() { onFinish?(nil) }
}

/// Cross-platform SwiftUI sheet for resolving sync conflicts.
public struct ConflictSheetContentView: View {
    @Bindable public var state: ConflictSheetState
    public init(state: ConflictSheetState) { self.state = state }

    public var body: some View {
        let words = state.words
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(words.title)
                    .font(.headline)
                Spacer(minLength: 8)
                Text(words.origin)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(words.explanation)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if words.canMerge {
                HStack(spacing: 6) {
                    bulkButton(state.platform.keepThisEverywhere, isSelected: state.choices.everywhere == .local) {
                        state.chooseEverywhere(.local)
                    }
                    bulkButton(state.platform.useOtherEverywhere, isSelected: state.choices.everywhere == .remote) {
                        state.chooseEverywhere(.remote)
                    }
                }

                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(state.choices.divergence.conflicts, id: \.id) { conflict in
                            conflictRow(conflict)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 330)
            }

            if !words.versions.isEmpty {
                HStack(spacing: 8) {
                    Text("Keep Both goes on with:")
                    Picker("Keep Both goes on with:", selection: Binding { state.selectedVersionID ?? words.versions.first?.id ?? "" } set: { state.selectedVersionID = $0 }) {
                        ForEach(words.versions, id: \.id) { version in
                            Text(version.text).tag(version.id)
                        }
                    }
                    .labelsHidden()
                }
            }

            Divider()

            if words.canMerge {
                Toggle(state.platform.keepsBackup, isOn: $state.choices.keepsCopy)
            }

            HStack(spacing: 8) {
                if words.canMerge {
                    Button("Keep Both") { state.keepBoth() }
                        .help(state.platform.keepBothHelp)
                    Spacer(minLength: 0)
                    Button("Cancel", role: .cancel) { state.cancel() }
                        .keyboardShortcut(.cancelAction)
                    Button("Merge & Sync") { state.merge() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Spacer(minLength: 0)
                    Button("Cancel", role: .cancel) { state.cancel() }
                        .keyboardShortcut(.cancelAction)
                    Button("Keep Both") { state.keepBoth() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .help(state.platform.keepBothHelp)
                }
            }
        }
        .padding(.top, 18)
        .padding(.bottom, 16)
        .padding(.horizontal, 20)
        .frame(width: 540, alignment: .leading)
    }

    private func bulkButton(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(isSelected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.1), in: .rect(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: isSelected ? 1.5 : 1)
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func conflictRow(_ conflict: MergeConflict) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(state.location(of: conflict))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(state.location(of: conflict))
                Spacer(minLength: 0)
                if let badge = conflict.badge {
                    Text(badge)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: .rect(cornerRadius: 4))
                }
            }
            HStack(spacing: 6) {
                sideCard(whose: state.platform.capitalizedDeviceName, value: state.summary(conflict, .local), isSelected: state.choices.sides[conflict.id] == .local) {
                    state.choose(.local, for: conflict.id)
                }
                sideCard(whose: state.platform.otherSide, value: state.summary(conflict, .remote), isSelected: state.choices.sides[conflict.id] == .remote) {
                    state.choose(.remote, for: conflict.id)
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(Color.controlGround.opacity(0.5), in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 1) }
    }

    private func sideCard(whose: String, value: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        let oneLine = value.replacingOccurrences(of: "\n", with: " ")
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(whose.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                Text(oneLine)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    // What tells two of one name apart is at the end.
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(height: 44)
            .background(isSelected ? Color.accentColor.opacity(0.14) : Color.textGround, in: .rect(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: isSelected ? 2 : 1)
            }
        }
        .buttonStyle(.plain)
        .help(value)
        .accessibilityLabel(whose + ": " + value)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
