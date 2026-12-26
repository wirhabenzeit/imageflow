import ImageFlowBookCore
import SwiftUI

/// The window in which a text of the book is edited (src/MarkdownWindow.tsx). `Source` is the platform's text view, with its own Find, spelling and Undo.
public struct MarkdownEditorView<Source: View>: View {
    @Bindable private var model: MarkdownEditorModel
    private let source: Source
    @State private var reviews = false

    public init(model: MarkdownEditorModel, @ViewBuilder source: () -> Source) { (self.model, self.source) = (model, source()) }

    public var body: some View {
        VStack(spacing: 0) {
            if model.conflict != nil { conflict } else if let problem = model.problem { failure(problem) } else if model.isReplaced { replaced }
            split
            Divider()
            footer
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $model.showsPreview) { Label("Preview", systemImage: "sidebar.trailing") }
                    .help(model.showsPreview ? "Hide Preview" : "Show Preview").accessibilityIdentifier("markdown.preview")
            }
        }
        .sheet(isPresented: $reviews) { review }
    }

    @ViewBuilder private var split: some View {
        #if os(macOS)
        HSplitView {
            source.frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
            if model.showsPreview { preview.frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity) }
        }
        #else
        HStack(spacing: 0) {
            source.frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.showsPreview {
                Divider()
                preview.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        #endif
    }

    private var preview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TextHeaderList(header: model.header)
                if model.preview.blocks.isEmpty { Text("Nothing written yet").foregroundStyle(.tertiary) }
                MarkdownPreviewView(preview: model.preview)
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(.background.secondary)
        .accessibilityLabel("Preview")
    }

    private var conflict: some View {
        banner("exclamationmark.triangle.fill", "This file changed outside ImageFlow", model.problem ?? "Your text is kept below. Choose which version to keep.") {
            Button("Review Outside Text…") { reviews = true }
            Button("Use Outside Text") { resolve(false) }
            Button("Keep My Text") { resolve(true) }
        }
    }
    private func failure(_ problem: String) -> some View {
        banner("exclamationmark.triangle.fill", model.isEdited ? "This text is not saved" : "This text cannot be read now", problem) {
            Button("Try Again") { Task { if model.isEdited { await model.save() } else { await model.refresh() } } }
        }
    }
    private var replaced: some View {
        banner("exclamationmark.triangle.fill", "This text was changed outside this window", "What you had typed here was replaced. Undo brings it back.") {
            Button("OK") { model.acknowledge() }
        }
    }
    private func resolve(_ keepsTyped: Bool) {
        guard let seen = model.conflict else { return }
        reviews = false
        Task { await model.resolve(keepingTyped: keepsTyped, seen: seen) }
    }
    private func banner(_ symbol: String, _ title: String, _ detail: String, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.yellow).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            buttons().fixedSize()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.yellow.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
    }
    private var review: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The text outside ImageFlow").font(.headline)
            ScrollView {
                Text(model.conflict ?? "").font(.body.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .background(.background, in: .rect(cornerRadius: 6)).overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
            HStack {
                Button("Use Outside Text") { resolve(false) }
                Button("Keep My Text") { resolve(true) }
                Spacer()
                Button("Cancel", role: .cancel) { reviews = false }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 420, idealWidth: 560, minHeight: 300, idealHeight: 420)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if model.isSaving { ProgressView().controlSize(.mini) }
            Text(model.status.rawValue).accessibilityIdentifier("markdown.status")
            Spacer(minLength: 12)
            Text(model.linkedPath.map { "Original outside the book: " + $0 } ?? "Saved inside this book").lineLimit(1).truncationMode(.middle).help(model.linkedPath ?? "")
            Spacer(minLength: 12)
            Text("\(model.header.words) word\(model.header.words == 1 ? "" : "s") · " + TextDialect.label(model.dialect)).fixedSize().accessibilityIdentifier("markdown.words")
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.vertical, 6)
    }
}

/// The header of a text, field by field, and what is wrong with it.
struct TextHeaderList: View {
    let header: TextHeader

    var body: some View {
        if let problem = header.problem {
            Label(problem.text, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
        if !header.fields.isEmpty {
            Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 4) {
                ForEach(Array(header.fields.enumerated()), id: \.offset) { _, field in
                    GridRow {
                        Text(field.name).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Text(field.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .font(.callout)
            .accessibilityElement(children: .contain).accessibilityLabel("Header")
        }
    }
}

/// What a text can be written in (src/dialects).
public enum TextDialect {
    public static let known: [(id: String?, label: String)] = [(nil, "Markdown"), ("obsidian", "Obsidian Markdown")]
    /// What a text can be changed to, with what it is now, which a later version may have set.
    public static func choices(with current: String?) -> [(id: String?, label: String)] { known + (known.contains { $0.id == current } ? [] : [(current, label(current))]) }
    public static func label(_ id: String?) -> String { known.first { $0.id == id }?.label ?? (id ?? "") + " (not known to this version)" }
}
