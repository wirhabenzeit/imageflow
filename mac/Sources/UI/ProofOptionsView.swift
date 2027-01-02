import Observation
import SwiftUI

/// The choices of Export Proof…: how many spreads share an A4 sheet, and whether the cover comes first.
public struct ProofChoices: Equatable, Sendable {
    /// `proofDensities` of src/proof-sheet.ts
    public static let densities = [1, 4, 12]
    public private(set) var spreadsPerSheet = 4
    public var includesCover = true

    public init() {}
    /// The last ones, which are offered again for any book.
    @MainActor public init(_ store: PanelPreferences) {
        choose(spreadsPerSheet: store.object("proof.spreadsPerSheet") as? Int ?? 0)
        includesCover = store.object("proof.includesCover") as? Bool ?? true
    }
    @MainActor public func save(to store: PanelPreferences) {
        store.set(spreadsPerSheet, "proof.spreadsPerSheet")
        store.set(includesCover, "proof.includesCover")
    }
    /// Another number than those offered changes nothing.
    public mutating func choose(spreadsPerSheet count: Int) { if Self.densities.contains(count) { spreadsPerSheet = count } }
}

/// The save panel's part of Export Proof….
@MainActor @Observable
public final class ProofOptionsState {
    public static let note = "A quick PDF for reading and sharing, on A4 sheets. It uses screen-sized photos and is not for print."

    public var choices: ProofChoices
    /// Whether the book has a cover to include. Without one the choice is not shown, and the last one stays.
    public let hasCover: Bool
    public var includesCover: Bool { hasCover && choices.includesCover }

    public init(_ choices: ProofChoices, hasCover: Bool) { (self.choices, self.hasCover) = (choices, hasCover) }
}

/// The choices, below the name and place of the PDF.
public struct ProofOptionsView: View {
    @Bindable private var state: ProofOptionsState

    public init(state: ProofOptionsState) { self.state = state }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Spreads per sheet:", selection: Binding { state.choices.spreadsPerSheet } set: { state.choices.choose(spreadsPerSheet: $0) }) {
                ForEach(ProofChoices.densities, id: \.self) { Text(String($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            if state.hasCover { Toggle("Include cover", isOn: $state.choices.includesCover) }
            Text(ProofOptionsState.note)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 380, alignment: .leading)
    }
}
