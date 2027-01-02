import Observation
import SwiftUI

/// The caption of a photo, in a field beside its box. It belongs to the photo, so it changes wherever the photo is printed with one.
@MainActor @Observable
public final class CaptionEditor {
    public let photo: String
    /// The box prints it.
    public let isPrinted: Bool
    /// The other places that have the photo.
    public let elsewhere: String?
    public let before: String
    public var text: String { didSet { if text != oldValue { typed() } } }
    public private(set) var problem: String?
    public var isSaving: Bool { saving != nil }
    private var saving: Task<String?, Never>?
    /// Saves the text, and says why if it could not.
    @ObservationIgnored private let save: (String) async -> String?
    /// Every text that is typed, for a backup.
    @ObservationIgnored public var onType: ((String) -> Void)?
    /// One of an earlier time, which the book does not have. It goes once the field has it, or it is dismissed.
    public private(set) var recovered: RecoveredText?
    @ObservationIgnored private var onRecovered: (() -> Void)?
    /// The editor has nothing more to do.
    @ObservationIgnored public var onEnd: (() -> Void)?
    private var hasEnded = false

    public init(photo: String, text: String, isPrinted: Bool, elsewhere: String?, save: @escaping (String) async -> String?) {
        (self.photo, before, self.text, self.isPrinted, self.elsewhere, self.save) = (photo, text, text, isPrinted, elsewhere, save)
    }

    /// `forget`: the user has it, or wants none of it.
    public func offer(_ text: RecoveredText, forget: @escaping () -> Void) { (recovered, onRecovered) = (text, forget) }
    public func answer(isTaken: Bool) {
        guard let recovered else { return }
        if isTaken, text != recovered.text { return text = recovered.text }
        drop()
    }
    private func typed() {
        problem = nil
        onType?(text)
        if text == recovered?.text { drop() }
    }
    private func drop() {
        let forget = onRecovered
        (recovered, onRecovered) = (nil, nil)
        forget?()
    }

    public var isChanged: Bool { !hasEnded && text != before }

    /// Saves what was typed and ends; if the book does not take it, says why, and the text stays.
    @discardableResult
    public func finish() async -> String? {
        if let saving { return await saving.value }
        guard isChanged else { end(); return nil }
        let task = Task { [text, save] in await save(text) }
        saving = task
        problem = await task.value
        saving = nil
        if problem == nil { end() }
        return problem
    }
    public func cancel() { end() }
    private func end() {
        guard !hasEnded else { return }
        hasEnded = true
        onEnd?()
    }

    /// "Also on p. 4, pp. 8–9 and the cover", of the labels of the places.
    public static func elsewhere(_ places: [String]) -> String? {
        guard let first = places.first else { return nil }
        let shown = places.count > 4 ? Array(places.prefix(3)) + ["\(places.count - 3) more places"] : places
        return "Also on " + (shown.count > 1 ? shown.dropLast().joined(separator: ", ") + " and " + shown[shown.count - 1] : first)
    }
}

public struct CaptionEditorView: View {
    @Bindable var model: CaptionEditor
    @FocusState private var isTyping: Bool
    public init(model: CaptionEditor) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeading("Caption")
            TextField("Caption", text: $model.text, axis: .vertical)
                .lineLimit(3...8).labelsHidden().focused($isTyping).disabled(model.isSaving)
                .accessibilityLabel("Caption of \(model.photo)")
            if let problem = model.problem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if let recovered = model.recovered {
                note("Unsaved text from \(recovered.typedAt.formatted(date: .abbreviated, time: .shortened)):")
                Text(recovered.text.isEmpty ? "(empty)" : recovered.text).font(.callout).lineLimit(3)
                HStack {
                    Button("Restore") { model.answer(isTaken: true) }
                    Button("Dismiss") { model.answer(isTaken: false) }
                }.controlSize(.small)
            }
            if !model.isPrinted { note("This layout doesn’t print captions.") }
            if let elsewhere = model.elsewhere { note(elsewhere) }
            HStack {
                Spacer()
                Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
                Button("Done") { Task { await model.finish() } }.keyboardShortcut(.defaultAction).disabled(model.isSaving)
            }
        }
        .controlSize(.regular)
        .padding(16)
        .frame(width: 300)
        .onAppear { isTyping = true }
    }
    private func note(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}
