import QuickLook
import SwiftUI

/// Manage Assets: every asset of the book with where it is from, where it is used and what is wrong with it.
public struct ManageAssetsView: View {
    @Bindable private var model: ManageAssetsModel
    /// What Quick Look shows, of `looked`.
    @State private var look: URL?
    @State private var looked: [URL] = []
    public init(model: ManageAssetsModel) { self.model = model }

    public var body: some View {
        VStack(spacing: 0) {
            table.overlay { if model.shown.isEmpty { empty } }
            Divider()
            if !model.unusedFiles.isEmpty {
                HStack {
                    Label(model.unusedTitle, systemImage: "doc.badge.clock").lineLimit(1)
                    Spacer()
                    Button("Review…") { model.showsUnusedFiles = true }
                }
                .padding(.horizontal, 14).padding(.vertical, 7)
                Divider()
            }
            footer
        }
        .toolbar { toolbar }
        .searchable(text: $model.search, placement: .toolbar, prompt: "Name")
        .quickLookPreview($look, in: looked)
        .sheet(isPresented: $model.showsUnusedFiles) { UnusedFilesView(model: model) }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Kind", selection: $model.kind) {
                Text("All").tag(AssetKind?.none)
                Text("Photos").tag(AssetKind?.some(.photo))
                Text("Texts").tag(AssetKind?.some(.text))
                Text("Files").tag(AssetKind?.some(.file))
            }
            .pickerStyle(.segmented).labelsHidden().accessibilityLabel("Kind")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: $model.needsAttentionOnly) { Label("Needs Attention Only", systemImage: "exclamationmark.triangle") }
                .help("Show only assets that are missing, cannot be reached or are out of date")
            Menu {
                Picker("Show", selection: $model.placement) {
                    Text("All Assets").tag(AssetFilter.Placement.all)
                    Text("Unused").tag(AssetFilter.Placement.unused)
                    Text("Used").tag(AssetFilter.Placement.placed)
                }
                .pickerStyle(.inline)
            } label: { Label("Filter", systemImage: model.placement == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }
                .help("Show used or unused assets")
            Button { model.run(.init(command: .importFiles, title: "Import…", items: [])) } label: { Label("Import…", systemImage: "plus") }.help("Import photos, texts and files").disabled(!model.isEnabled)
        }
    }

    private var table: some View {
        Table(model.shown, selection: $model.selection, sortOrder: $model.order) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { AssetNameCell(item: $0) }.width(min: 180, ideal: 300)
            TableColumn("Kind", value: \.kindTitle) { Text($0.kindTitle).foregroundStyle(.secondary) }.width(min: 46, ideal: 56, max: 90)
            TableColumn("Source", value: \.sourceTitle) { Text($0.sourceTitle).foregroundStyle(.secondary) }.width(min: 60, ideal: 120)
            TableColumn("Used On", value: \.usedOn, comparator: .localizedStandard) { Text($0.usedOn).foregroundStyle($0.isUnused ? .tertiary : .secondary).help($0.usedOn) }.width(min: 70, ideal: 170)
            TableColumn("Status", value: \.status) { item in
                if let label = item.stateLabel {
                    Label(label, systemImage: item.isPending ? "clock" : item.isAvailable ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle.fill")
                        .foregroundStyle(item.isPending || item.isAvailable ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange)).help(item.problem ?? label)
                }
            }
            .width(min: 70, ideal: 130)
        }
        .contextMenu(forSelectionType: AssetItem.ID.self) { menu($0) } primaryAction: { ids in
            if let choice = model.menu(for: ids).joined().first(where: { $0.command == .quickLook }) { run(choice) }
        }
        .onKeyPress(.space) {
            if let choice = model.menu(for: model.selection).joined().first(where: { $0.command == .quickLook }) { run(choice) }
            return .handled
        }
        .onDeleteCommandIfThere {
            if let choice = model.menu(for: model.selection).joined().first(where: { $0.command == .remove }) { run(choice) }
        }
        .accessibilityLabel("Assets")
    }
    @ViewBuilder private func menu(_ ids: Set<AssetItem.ID>) -> some View {
        let groups = model.menu(for: ids)
        ForEach(groups.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(groups[index]) { choice in
                Button(choice.title, role: choice.command == .remove ? .destructive : nil) { run(choice) }
                    .disabled(!choice.isEnabled || !model.isEnabled && ManageAssetsModel.edits(choice.command))
            }
        }
    }
    private func run(_ choice: ManageAssetsModel.Choice) {
        guard choice.command == .quickLook else { return model.run(choice) }
        looked = choice.items.compactMap(\.path).map { URL(fileURLWithPath: $0) }
        look = look == nil ? looked.first : nil
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(model.items.isEmpty ? "No Assets" : "No Matching Assets", systemImage: "photo.on.rectangle.angled")
        } description: {
            if model.items.isEmpty { Text("Import photos, texts and files to add them to this book.") }
        } actions: {
            if !model.items.isEmpty { Button("Clear Search and Filters") { model.showAll() } }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let progress = model.progress {
                ProgressView().controlSize(.small)
                Text(progress).lineLimit(1)
                Button("Cancel") { model.onCancel?() }.controlSize(.small)
                Spacer(minLength: 0)
            } else {
                Text(model.notice ?? model.summary).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(model.notice ?? "").accessibilityIdentifier("assets.summary")
                Spacer(minLength: 12)
                ForEach(model.buttons) { choice in
                    Button(choice.title) { model.run(choice) }.fixedSize().disabled(!choice.isEnabled || !model.isEnabled && ManageAssetsModel.edits(choice.command))
                }
            }
        }
        .frame(minHeight: 24)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

private extension View {
    /// ⌫ on the Mac.
    @ViewBuilder func onDeleteCommandIfThere(_ action: @escaping () -> Void) -> some View {
        #if os(macOS)
        onDeleteCommand(perform: action)
        #else
        self
        #endif
    }
}

extension AssetItem {
    var kindTitle: String { kind == .photo ? "Photo" : kind == .text ? "Text" : "File" }
    var sourceTitle: String { AssetFilter.sourceTitle(provider ?? .package) }
    var usedOn: String { usage.isEmpty ? "Not placed" : usage }
    /// For sorting: what needs something comes first.
    var status: String { needsAttention ? " " + (stateLabel ?? "") : stateLabel ?? "~" }
}

private struct AssetNameCell: View {
    let item: AssetItem
    @State private var image: CGImage?

    var body: some View {
        HStack(spacing: 8) {
            PanelThumbnail(image: image, symbol: item.kind == .photo ? "photo" : item.kind == .text ? "doc.text" : "doc", size: CGSize(width: 40, height: 30))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                if item.name != item.fileName { Text(item.fileName).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
        }
        .help(item.path ?? item.fileName)
        .task(id: item.thumbnailPath) {
            guard let path = item.thumbnailPath else { return image = nil }
            image = await Task.detached { ThumbnailLoader.load(contentsOfFile: path) }.value
        }
    }
}

extension PlatformCapabilities {
    var unusedFilesNote: String {
        "Left in the book by removed assets or undone imports. Nothing you can undo needs them. If the book is in a folder that other \(devicesName) change too, a file may have come before the book that uses it. Choose the files to move to the Trash."
    }
}

/// The files the book does not use any more, which the user may move to the Trash.
struct UnusedFilesView: View {
    @Bindable var model: ManageAssetsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Files the Book No Longer Uses").font(.headline)
                Text(model.platform.unusedFilesNote).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            List(model.unusedFiles) { file in
                HStack {
                    Toggle(isOn: Binding { model.chosenFiles.contains(file.id) } set: { isOn in if isOn { model.chosenFiles.insert(file.id) } else { model.chosenFiles.remove(file.id) } }) {
                        Text(file.name).lineLimit(1).truncationMode(.middle).help(file.id)
                    }
                    Spacer()
                    Text(ManageAssetsModel.size([file])).foregroundStyle(.secondary).monospacedDigit()
                    Button(model.platform.showInFileBrowser, systemImage: "magnifyingglass") { model.onRevealUnused?(file.id) }.labelStyle(.iconOnly).buttonStyle(.borderless).help(model.platform.showInFileBrowser)
                }
            }
            .frame(minHeight: 160)
            HStack {
                Button(model.leaving.count == model.unusedFiles.count ? "Select None" : "Select All") {
                    model.chosenFiles = model.leaving.count == model.unusedFiles.count ? [] : Set(model.unusedFiles.map(\.id))
                }
                Spacer()
                Button("Cancel", role: .cancel) { model.showsUnusedFiles = false }.keyboardShortcut(.cancelAction)
                Button("Move \(model.leaving.count) File\(model.leaving.count == 1 ? "" : "s") to Trash") {
                    model.showsUnusedFiles = false
                    model.trash()
                }
                .disabled(model.leaving.isEmpty || !model.isEnabled)
            }
        }
        .padding(20)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 300, idealHeight: 380)
    }
}
