import Foundation
import Observation
import SwiftUI

public enum PanelMetrics {
    /// Where the words and the controls of a side panel begin.
    public static let inset: CGFloat = 16
}

/// Whether a section is open, which is remembered.
@MainActor @Observable
public final class PanelFold: Hashable {
    @ObservationIgnored private let preference: String
    @ObservationIgnored public var onChange: (() -> Void)?
    /// How tall the section is, for the checks.
    @ObservationIgnored public var height: CGFloat = 0
    public var isOpen: Bool {
        didSet {
            guard isOpen != oldValue else { return }
            PanelPreferences.setFlag(preference, !isOpen)
            onChange?()
        }
    }
    /// `preference`: true for a section that is folded.
    public init(_ preference: String) {
        self.preference = preference
        isOpen = !PanelPreferences.flag(preference)
    }

    nonisolated public static func == (a: PanelFold, b: PanelFold) -> Bool { a === b }
    nonisolated public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// A section of a side panel: a heading that folds it, anywhere on its line. A rail has no headings, and shows all of it.
public struct PanelSection<Content: View>: View {
    public let title: String
    public var hasHeading: Bool
    @Binding public var isOpen: Bool
    @ViewBuilder public let content: Content

    public init(title: String, hasHeading: Bool = true, isOpen: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.title = title
        self.hasHeading = hasHeading
        _isOpen = isOpen
        self.content = content()
    }

    public var body: some View {
        DisclosureGroup(isExpanded: $isOpen) { content } label: {
            PanelHeading(title)
        }
        .disclosureGroupStyle(PanelDisclosure(hasHeading: hasHeading))
    }
}

/// A name in a side panel. It is one line at every width, and cut at its end where there is no room.
public struct PanelLabel: View {
    /// How tall each is shown, for the checks.
    @MainActor public static var heights: [String: Double]? = ProcessInfo.processInfo.environment["IMAGEFLOW_TEST_CONTROL"] == "1" ? [:] : nil

    private let text: String
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(text).lineLimit(1).truncationMode(.tail)
            .onGeometryChange(for: Double.self) { $0.size.height } action: { if Self.heights != nil { Self.heights?[text] = $0 } }
    }
}

/// The heading of a part of a side panel.
public struct PanelHeading: View {
    private let title: String
    public init(_ title: String) { self.title = title }
    public var body: some View { PanelLabel(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader) }
}

public extension View {
    /// The size of what is in a side panel.
    func panelControls() -> some View { controlSize(.small).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading) }
}

private struct PanelDisclosure: DisclosureGroupStyle {
    let hasHeading: Bool
    @Environment(\.accessibilityReduceMotion) private var isStill

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasHeading {
                Button { withAnimation(isStill ? nil : .easeOut(duration: 0.18)) { configuration.isExpanded.toggle() } } label: {
                    HStack(spacing: 4) {
                        configuration.label
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                    }
                    .frame(height: 26)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(configuration.isExpanded ? "expanded" : "collapsed")
            }
            if configuration.isExpanded || !hasHeading { configuration.content.padding(.top, hasHeading ? 4 : 0).padding(.bottom, 6) }
        }
    }
}
