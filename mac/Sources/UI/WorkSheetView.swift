import Observation
import SwiftUI

/// Something that takes a while and that the user waits for, on a sheet.
@MainActor @Observable
public final class WorkState {
    public let title: String
    public var detail = ""
    /// nil while it is not known.
    public var done: Double?
    /// From some step on it is only waited for.
    public var canCancel = true
    @ObservationIgnored public var onCancel: () -> Void = {}
    public init(_ title: String) { self.title = title }
}

public struct WorkSheetView: View {
    let state: WorkState
    public init(state: WorkState) { self.state = state }
    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(state.title).font(.headline)
            ProgressView(value: state.done)
            HStack {
                Text(state.detail.isEmpty ? " " : state.detail).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Cancel", role: .cancel) { state.onCancel() }.keyboardShortcut(.cancelAction).disabled(!state.canCancel)
            }
        }
        .padding(20).frame(width: 380)
    }
}

/// Below the save panel of Duplicate.
@MainActor @Observable
public final class DuplicateOptions {
    public var includesFiles = true
    /// The book has files or photos outside its folder.
    public let hasLinks: Bool
    /// The copy is sent to iCloud as a book of its own.
    public let syncsToCloud: Bool
    public init(hasLinks: Bool, syncsToCloud: Bool) { (self.hasLinks, self.syncsToCloud) = (hasLinks, syncsToCloud) }
}

public struct DuplicateOptionsView: View {
    @Bindable var options: DuplicateOptions
    public init(options: DuplicateOptions) { self.options = options }
    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if options.hasLinks {
                Toggle("Include all files", isOn: $options.includesFiles)
                note(options.includesFiles ? "The copy has the originals of all its photos, texts and files, and works on any Mac." : "Linked files keep their full paths, and photos from other sources stay linked to them.")
            }
            if options.syncsToCloud { note("The copy syncs as a new book. iCloud cannot copy its originals, so they are uploaded again and count toward your iCloud storage a second time.") }
        }
        .padding(.horizontal, 20).padding(.vertical, 12).frame(width: 440, alignment: .leading)
    }
    private func note(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}
