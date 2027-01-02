import CoreGraphics
import Foundation
import ImageFlowBookCore
import Observation
import SwiftUI

/// The Inspector of an asset that is selected in the strip, in place of the sections of the sheet.
@MainActor @Observable
public final class AssetInspectorModel {
    public struct Photo: Equatable, Sendable {
        public var width: Int?, height: Int?
        /// By the camera's clock, `YYYY-MM-DDTHH:MM:SS`; `isEstimated`: only when its file was changed last.
        public var captured: String?, isEstimated = false
        /// The pixels per inch at which the book would have it printed.
        public var resolution: Double?
        public var rating: Int?, flag: PhotoFlag?, color: AssetColorLabel?, isFavorite = false
        /// What the book says of it, and what its library or its file does: "title", "caption", "credit", "altText".
        public var own: [String: String] = [:], provided: [String: String] = [:]
        public init() {}
    }
    public struct Text: Equatable, Sendable {
        public let header: TextHeader, preview: MarkdownPreview, headings: Int
        /// It is shown from the book's copy, as the original is not on this device.
        public var isCopy = false
        public init(_ contents: String, dialect: String?) {
            header = TextHeader(contents, dialect: dialect)
            let whole = MarkdownPreview(header.body)
            headings = whole.blocks.count { if case .heading = $0.kind { true } else { false } }
            preview = whole.beginning(60)
        }
    }
    public enum Details: Equatable, Sendable {
        case photo(Photo)
        /// `text`: nil where it cannot be read. `program`: the one its folder belongs to.
        case text(Text?, dialect: String?, program: String?)
        case file
    }
    public enum Action: Equatable, Sendable { case quickLook, edit, openInProgram, locate, copy, refresh, showInLibrary }

    public private(set) var item: AssetItem?
    public private(set) var details: Details = .file
    public private(set) var fields: [AssetField] = []
    public private(set) var isEnabled = true
    @ObservationIgnored public var onGoTo: ((String) -> Void)?
    @ObservationIgnored public var onAction: ((Action, AssetItem) -> Void)?
    /// The photo's ID, the field and what it holds; nil has its library's count again.
    @ObservationIgnored public var onField: ((String, AssetField, String?) -> Void)?
    @ObservationIgnored public var onDialect: ((String, String?) -> Void)?
    @ObservationIgnored public var onClose: (() -> Void)?
    /// How tall the section is, for the checks.
    @ObservationIgnored public var height: CGFloat = 0

    public init() {}

    /// What was typed for another photo is entered first.
    public func show(_ next: AssetItem?, _ details: Details = .file, enabled: Bool = true) {
        if next?.id != item?.id {
            commitPending()
            fields = []
        }
        if item != next { item = next }
        if self.details != details { self.details = details }
        if isEnabled != enabled { isEnabled = enabled }
        if case .photo(let photo) = details, let source = next?.source {
            if fields.isEmpty {
                fields = AssetField.all.map { key, label, isLong in
                    let field = AssetField(key, label, isLong: isLong)
                    field.onCommit = { [weak self, weak field] value in if let field { self?.onField?(source, field, value) } }
                    return field
                }
            }
            for field in fields { field.show(own: photo.own[field.key], provided: photo.provided[field.key]) }
        } else if !fields.isEmpty { fields = [] }
    }
    public func commitPending() { for field in fields { field.commit() } }
    /// What is typed and not in the book.
    public var uncommitted: (field: AssetField, value: String)? { fields.lazy.compactMap { field in field.uncommitted.map { (field, $0) } }.first }

    // MARK: What it says

    public struct Fact: Equatable, Sendable, Identifiable {
        public let label: String, value: String
        public var help: String?
        public var id: String { label }
    }
    public var facts: [Fact] {
        switch details {
        case .photo(let photo): Self.facts(photo)
        case .text(let text?, _, _): Self.facts(text)
        default: []
        }
    }
    static func facts(_ photo: Photo) -> [Fact] {
        var facts: [Fact] = []
        if let captured = photo.captured, let shown = captureText(captured, isEstimated: photo.isEstimated) {
            facts.append(Fact(label: photo.isEstimated ? "Modified" : "Captured", value: shown, help: photo.isEstimated ? "The photo does not say when it was taken. This is when its file was last changed." : nil))
        }
        if let width = photo.width, let height = photo.height, width > 0, height > 0 {
            facts.append(Fact(label: "Size", value: "\(width) × \(height) px · " + (Double(width) * Double(height) / 1e6).formatted(.number.precision(.fractionLength(1))) + " MP"))
            if let resolution = photo.resolution, resolution > 0 {
                let sides = [width, height].map { (Double($0) / resolution * 2.54).formatted(.number.precision(.fractionLength(1)).grouping(.never)) }
                facts.append(Fact(label: "Prints up to", value: sides.joined(separator: " × ") + " cm at \(resolution.formatted()) ppi", help: "The resolution this book is printed with"))
            }
        }
        return facts
    }
    static func facts(_ text: Text) -> [Fact] {
        let words = text.header.words, characters = text.header.characters
        return [Fact(label: "Length", value: "\(words.formatted()) word\(words == 1 ? "" : "s") · \(characters.formatted()) character\(characters == 1 ? "" : "s")")]
            + (text.headings > 0 ? [Fact(label: "Headings", value: text.headings.formatted())] : [])
    }
    /// The camera's clock has no zone, so it is read and written in one and the same.
    static func captureText(_ captured: String, isEstimated: Bool) -> String? {
        var clock = Date.ISO8601FormatStyle(timeZone: .gmt)
        clock = clock.year().month().day().time(includingFractionalSeconds: false).dateTimeSeparator(.standard)
        guard let time = try? clock.parse(captured) else { return nil }
        var style = isEstimated ? Date.FormatStyle(date: .abbreviated, time: .omitted) : Date.FormatStyle(date: .abbreviated, time: .shortened).weekday(.abbreviated)
        style.timeZone = .gmt
        return time.formatted(style)
    }
    /// How a photo is drawn whose problem is only that its original is elsewhere is no error.
    public var isProblemMild: Bool { item.map { $0.isPending || $0.thumbnailPath != nil || $0.isAvailable } ?? true }
    public var isTextCopy: Bool { if case .text(let text?, _, _) = details { text.isCopy } else { false } }
    /// What to do about it or with it, in order.
    public var actions: [(action: Action, title: String)] {
        guard let item else { return [] }
        var actions: [(Action, String)] = []
        if case .text(_, _, let program) = details {
            if item.isAvailable || isTextCopy { actions.append((.edit, "Edit Text…")) }
            if let program, item.isAvailable { actions.append((.openInProgram, "Open in " + program)) }
        }
        if !item.isAvailable, !item.isPending, item.repairs.contains(.locate) { actions.append((.locate, "Locate…")) }
        if item.isOutOfDate, item.provider == .lightroom { actions.append((.refresh, "Refresh from Lightroom Classic")) }
        if !item.isInBook, item.isAvailable || isTextCopy { actions.append((.copy, "Copy into Book…")) }
        if item.isAvailable, item.provider == .lightroom { actions.append((.showInLibrary, "Show in Lightroom Classic")) }
        if item.isAvailable, item.provider == .photos { actions.append((.showInLibrary, "Show in Photos")) }
        return actions
    }
    public func act(_ action: Action) { if let item { onAction?(action, item) } }
}

/// One of the words that a photo has: what the book says, in place of what its library or its file does.
@MainActor @Observable
public final class AssetField: Identifiable {
    static let all: [(key: String, label: String, isLong: Bool)] = [("title", "Title", false), ("caption", "Caption", true), ("credit", "Credit", false), ("altText", "Alt text", true)]

    public let key: String, label: String, isLong: Bool
    public private(set) var own: String?
    public private(set) var provided: String?
    /// What the user is typing; nil while the field shows what the book has.
    private var typed: String?
    @ObservationIgnored public var onCommit: ((String?) -> Void)?

    init(_ key: String, _ label: String, isLong: Bool) { (self.key, self.label, self.isLong) = (key, label, isLong) }

    func show(own: String?, provided: String?) {
        // What the book has now is what was entered.
        if typed == own { typed = nil }
        if self.own != own { self.own = own }
        if self.provided != provided { self.provided = provided }
    }
    public var text: String {
        get { typed ?? own ?? "" }
        set { typed = newValue }
    }
    /// Shown where the book says nothing of its own.
    public var placeholder: String { provided ?? "" }
    /// The library has something else to say.
    public var isChanged: Bool { own != nil && provided != nil && own != provided }
    public var uncommitted: String? { typed.flatMap { $0 == own ?? "" ? nil : $0 } }
    public func commit() {
        guard let value = uncommitted else { return typed = nil }
        onCommit?(value)
    }
    public func revert() {
        typed = nil
        onCommit?(nil)
    }
    /// The book did not take it.
    public func discard() { typed = nil }
}

extension PlatformCapabilities { var textIsCopy: String { "The original is not on \(deviceName). The book keeps a copy of the text." } }

public struct AssetInspectorView: View {
    @Environment(\.platformCapabilities) private var platform
    let model: AssetInspectorModel
    @FocusState private var focus: String?
    public init(model: AssetInspectorModel) { self.model = model }

    public var body: some View {
        if let item = model.item {
            VStack(alignment: .leading, spacing: 14) {
                heading(item)
                preview(item)
                if !model.actions.isEmpty { actions }
                facts
                group("Placed on") { places(item) }
                if case .photo = model.details { group("Details") { fields } }
                if case .text(let text, _, _) = model.details, let text {
                    if text.header.problem != nil || !text.header.fields.isEmpty { group("Header") { TextHeaderList(header: text.header) } }
                    if !text.preview.blocks.isEmpty { group("Preview") { textPreview(text.preview) } }
                }
            }
            .panelControls()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Selected asset")
            // A field that goes, as the panel does, has no focus to lose.
            .onDisappear { model.commitPending() }
            .onChange(of: focus) { before, _ in model.fields.first { $0.key == before }?.commit() }
        }
    }

    private func heading(_ item: AssetItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                PanelHeading(item.kind == .photo ? "Photo" : item.kind == .text ? "Text" : "File")
                Spacer()
                Button("Show the Sheet’s Settings", systemImage: "xmark") { model.onClose?() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show the settings of the sheet")
            }
            .frame(minHeight: 26)
            Text(item.name).font(.headline).lineLimit(3).textSelection(.enabled).help(item.path ?? item.fileName)
            Text(AssetFilter.sourceTitle(item.provider ?? .package) + (item.name == item.fileName ? "" : " · " + item.fileName)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(item.path ?? item.fileName)
            if item.isOutOfDate { note("Lightroom Classic has a newer version of this photo.", "arrow.triangle.2.circlepath", .secondary) }
            else if model.isTextCopy { note(platform.textIsCopy, "doc.on.doc", .secondary) }
            else if let problem = item.problem { note(problem, item.isPending ? "clock" : "exclamationmark.triangle", model.isProblemMild ? .secondary : .red) }
        }
    }
    private func note(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol).foregroundStyle(color).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 2)
    }
    @ViewBuilder private func preview(_ item: AssetItem) -> some View {
        if item.kind == .photo {
            Button { model.act(.quickLook) } label: {
                // Enough for the width of the Inspector, and the 240 points that the preview is high at most, on a Retina screen.
                ThumbnailReader(path: item.thumbnailPath, maxPixelSize: 720) { image in
                    if let image { Image(decorative: image, scale: 2).resizable().scaledToFit() }
                    else { ZStack { Rectangle().fill(.quaternary.opacity(0.6)); Image(systemName: "photo").font(.title).foregroundStyle(.secondary) }.aspectRatio(1.5, contentMode: .fit) }
                }
                .clipShape(.rect(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.separator, lineWidth: 0.5) }
                .frame(maxWidth: .infinity, maxHeight: 240)
            }
            .buttonStyle(.plain).disabled(item.path == nil && item.thumbnailPath == nil).help("Quick Look").accessibilityLabel("Quick Look")
        }
    }
    private var actions: some View {
        // As many beside each other as there is room for.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { buttons }
            VStack(alignment: .leading, spacing: 6) { buttons }
        }
    }
    private var buttons: some View {
        ForEach(model.actions, id: \.title) { choice in Button(choice.title) { model.act(choice.action) }.fixedSize().disabled(!model.isEnabled && [.edit, .copy, .locate].contains(choice.action)) }
    }
    private var facts: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
            ForEach(model.facts) { fact in row(fact.label) { Text(fact.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }.help(fact.help ?? "") }
            if case .photo(let photo) = model.details { AssetMarks(photo: photo) }
            if case .text(_, let dialect, _) = model.details, let id = model.item?.source {
                row("Syntax") {
                    Picker("Syntax", selection: Binding { dialect } set: { if $0 != dialect { model.onDialect?(id, $0) } }) {
                        ForEach(TextDialect.choices(with: dialect), id: \.id) { Text($0.label).tag($0.id) }
                    }
                    .labelsHidden().fixedSize().disabled(!model.isEnabled).help("What the text is written in besides Markdown")
                }
            }
        }
    }
    @ViewBuilder private func places(_ item: AssetItem) -> some View {
        if !item.places.contains(where: { !$0.isAside }) { Text("Not placed").foregroundStyle(.secondary) }
        ForEach(Array(item.places.enumerated()), id: \.offset) { _, place in
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if place.isAside { Text("Set aside on").foregroundStyle(.secondary) }
                if let sheet = place.sheet { Button(place.label) { model.onGoTo?(sheet) }.looksLikeLink().fixedSize() } else { Text(place.label) }
                if let layout = place.layout { Text("· " + layout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(layout) }
            }
        }
    }
    private var fields: some View {
        ForEach(model.fields) { field in
            @Bindable var field = field
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(field.label)
                    if field.isChanged {
                        Spacer(minLength: 4)
                        Button("Revert") { field.revert() }.looksLikeLink().disabled(!model.isEnabled)
                            .help("Use the source’s " + field.label.lowercased() + " again: " + field.placeholder)
                            .accessibilityLabel("Revert to the source’s " + field.label.lowercased())
                    }
                }
                TextField(field.label, text: $field.text, prompt: Text(field.placeholder), axis: field.isLong ? .vertical : .horizontal)
                    .labelsHidden().textFieldStyle(.roundedBorder).lineLimit(field.isLong ? 1...6 : 1...1)
                    .focused($focus, equals: field.key).onSubmit { field.commit() }.disabled(!model.isEnabled)
                    .accessibilityLabel(field.label).accessibilityIdentifier("asset." + field.key)
            }
        }
    }
    private func textPreview(_ preview: MarkdownPreview) -> some View {
        Button { model.act(.quickLook) } label: {
            MarkdownPreviewView(preview: preview, isSmall: true)
                .padding(10).frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(maxHeight: 260, alignment: .top).clipped()
                .background(.background, in: .rect(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.separator, lineWidth: 0.5) }
                .contentShape(.rect)
        }
        .buttonStyle(.plain).help("Quick Look").accessibilityLabel("Quick Look of the text")
    }
    private func row(_ label: String, @ViewBuilder _ value: () -> some View) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            value().frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
    private func group(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider()
            PanelLabel(title).fontWeight(.semibold).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// The marks a photo has in its library, as rows of the facts.
struct AssetMarks: View {
    let photo: AssetInspectorModel.Photo

    var body: some View {
        if let rating = photo.rating, rating > 0 {
            row("Rating", "\(rating) star\(rating == 1 ? "" : "s")") { HStack(spacing: 1) { ForEach(0..<min(rating, 5), id: \.self) { _ in Image(systemName: "star.fill") } }.foregroundStyle(.yellow) }
        }
        if let flag = photo.flag {
            row("Flag", flag == .pick ? "Picked" : "Rejected") { Label(flag == .pick ? "Picked" : "Rejected", systemImage: flag == .pick ? "flag.fill" : "flag.slash.fill") }
        }
        if let color = photo.color {
            row("Color label", color.title) { Label { Text(color.title) } icon: { Image(systemName: "circle.fill").foregroundStyle(color.color) } }
        }
        if photo.isFavorite { row("Favorite", "Yes") { Image(systemName: "heart.fill").foregroundStyle(.pink) } }
    }
    private func row(_ label: String, _ spoken: String, @ViewBuilder _ value: () -> some View) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            value().frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityValue(spoken)
    }
}

extension AssetColorLabel {
    var color: Color {
        switch self {
        case .red: .red
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        }
    }
}

extension View {
    /// A button in running text.
    @ViewBuilder func looksLikeLink() -> some View {
        #if os(macOS)
        buttonStyle(.link)
        #else
        buttonStyle(.borderless)
        #endif
    }
}
