import ImageFlowEditing
import Observation
import SwiftUI

/// Observable state for a book with no spreads yet: opening spreads and layouts that can start a book.
@MainActor @Observable
public final class EmptyBookState {
    public var isVisible = false
    public var isEnabled = true
    public var isCard = false
    public var openingCount = 0
    public var layoutLabels: [String] = []
    public var problemMessage: String?

    @ObservationIgnored public var onOpening: (() -> Void)?
    @ObservationIgnored public var onLayout: ((Int) -> Void)?

    public init() {}

    public var openingTitle: String {
        openingCount == 1 ? "Add the Opening Spread" : "Add the \(openingCount) Opening Spreads"
    }

    public var effectiveProblem: String? {
        if let problemMessage { return problemMessage }
        return layoutLabels.isEmpty ? "This template has no layout that can start a book." : nil
    }

    /// Choices currently offered, for UI checks.
    public var choices: [String] {
        guard isVisible else { return [] }
        return (openingCount > 0 ? [openingTitle] : []) + layoutLabels
    }

    /// Combined text shown, for UI checks.
    public var text: String {
        guard isVisible else { return "" }
        return ["This book has no spreads yet", effectiveProblem].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    public func show(_ choices: FirstSpreads?, problem reason: String? = nil, belowCover: Bool = false) {
        show(openingCount: choices?.opening.count ?? 0, layoutLabels: choices?.layouts.map(\.label) ?? [], visible: choices != nil || reason != nil, problem: reason, belowCover: belowCover)
    }

    public func show(openingCount: Int, layoutLabels: [String], visible: Bool = true, problem reason: String? = nil, belowCover: Bool = false) {
        isVisible = visible
        guard isVisible else { return }
        self.openingCount = openingCount
        self.layoutLabels = layoutLabels
        problemMessage = reason
        isCard = belowCover
    }

    @discardableResult
    public func press(_ choice: String) -> Bool {
        guard isEnabled, isVisible else { return false }
        if openingCount > 0, choice == openingTitle {
            onOpening?()
            return true
        }
        if let index = layoutLabels.firstIndex(of: choice) {
            onLayout?(index)
            return true
        }
        return false
    }
}

/// Cross-platform SwiftUI empty-book prompt, shown over the canvas or as a card below the cover.
public struct EmptyBookContentView: View {
    public let state: EmptyBookState
    public init(state: EmptyBookState) { self.state = state }

    public var body: some View {
        VStack(spacing: 12) {
            Text("This book has no spreads yet")
                .font(.title3.weight(.medium))

            if state.openingCount > 0 {
                Button(state.openingTitle) { state.onOpening?() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!state.isEnabled)
            }

            if !state.layoutLabels.isEmpty {
                Menu("Start with a Layout") {
                    ForEach(Array(state.layoutLabels.enumerated()), id: \.offset) { index, label in
                        Button(label) { state.onLayout?(index) }
                    }
                }
                .controlSize(.large)
                .fixedSize()
                .disabled(!state.isEnabled)
            }

            if let problem = state.effectiveProblem {
                Text(problem)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 24)
        .background(cardBackground, in: .rect(cornerRadius: 10))
        .accessibilityIdentifier("empty-book")
    }

    private var cardBackground: Color {
        guard state.isCard else { return .clear }
        #if os(macOS)
        return Color(nsColor: .windowBackgroundColor).opacity(0.96)
        #else
        return Color(uiColor: .secondarySystemBackground).opacity(0.96)
        #endif
    }
}
