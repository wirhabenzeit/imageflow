import Foundation
import ImageFlowPageChannel
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A text typed into the open field at an earlier time, which the book does not have.
public struct RecoveredText: Equatable, Sendable {
    public let session: String, text: String, typedAt: Date
    /// The field had another text when this was typed.
    public let isOutdated: Bool
    public init(session: String, text: String, typedAt: Date, isOutdated: Bool) { (self.session, self.text, self.typedAt, self.isOutdated) = (session, text, typedAt, isOutdated) }
}

/// What the app says or asks about the text that is open on the sheet, above its bar. The page reports the facts (`EditBarReport`), and keeps what is typed all the while.
public enum EditBarNote: Equatable, Sendable {
    /// Escape over what is not saved.
    case discard(label: String)
    /// It could not be saved, or cannot be now. `text`: what is typed.
    case problem(words: String, text: String?)
    case recovered(RecoveredText)

    /// The one that matters most, if there is any.
    public init?(_ state: EditBarState, _ recovered: RecoveredText?) {
        guard state.kind == .text else { return nil }
        if state.asksToDiscard { self = .discard(label: state.label) }
        else if let problem = state.problem { self = .problem(words: Self.words(problem), text: (state.draft.map { $0.text != $0.before ? $0.text : nil }) ?? nil) }
        else if let recovered { self = .recovered(recovered) }
        else { return nil }
    }

    static func words(_ problem: EditBarProblem) -> String {
        func sentence(_ text: String?, else other: String) -> String { text.flatMap { $0.isEmpty ? nil : $0 } ?? other }
        return switch problem.kind {
        case "invalid": sentence(problem.detail, else: "The field does not take this text.") + " Correct it, or discard it to continue."
        case "changed": "This text changed elsewhere while you were typing. Copy yours, then discard it to continue."
        case "paused": sentence(problem.detail, else: "Editing is paused.") + " Your typing is kept. Wait, or copy it and discard it to continue."
        case "not-saved": "The text was not saved. Your typing is kept. Choose Done to try again, or copy it and discard it to continue."
        case "no-answer": "The text was not saved yet. Finish the word you are composing, and choose Done again."
        default: sentence(problem.detail, else: "The text editor stopped.") + " Copy your text, then discard it to continue."
        }
    }
}

struct EditBarNoteView: View {
    let note: EditBarNote
    let controller: EditBarController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch note {
            case .discard(let label):
                words("Discard the changes to “\(label)”?")
                HStack {
                    Spacer()
                    Button("Discard Changes", role: .destructive) { controller.onCommand?(.discard) }.help("Discard Changes (⌘⌫)")
                    Button("Keep Editing") { controller.onCommand?(.keep) }.buttonStyle(.borderedProminent).help("Keep Editing (↩)")
                }
            case .problem(let problem, let text):
                words(problem)
                HStack {
                    Spacer()
                    if let text { Button("Copy Text") { copy(text) } }
                    Button("Discard Changes", role: .destructive) { controller.onCommand?(.discard) }
                }
            case .recovered(let recovered):
                words("Unsaved text from \(recovered.typedAt.formatted(date: .abbreviated, time: .shortened))\(recovered.isOutdated ? ", typed before this field last changed" : ""):")
                Text(recovered.text.isEmpty ? "(empty)" : recovered.text).font(.callout).foregroundStyle(.secondary).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Dismiss") { controller.onRecovered?(recovered, false) }
                    Button("Restore") { controller.onRecovered?(recovered, true) }.disabled(!controller.snapshot.takesText)
                }
            }
        }
        .controlSize(.small)
        .padding(12)
        .modifier(EditBarGround())
        .accessibilityElement(children: .contain)
        
        .onAppear { announce() }
        .onChange(of: note) { announce() }
    }

    private func words(_ text: String) -> some View { Text(text).font(.callout).fixedSize(horizontal: false, vertical: true) }
    /// The keys stay in the text, so VoiceOver would not come across it.
    private func announce() {
        let text = switch note {
        case .discard(let label): "Discard the changes to \(label)? Press Return to keep editing."
        case .problem(let words, _): words
        case .recovered: "There is unsaved text from an earlier time for this field."
        }
        AccessibilityNotification.Announcement(text).post()
    }
    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
