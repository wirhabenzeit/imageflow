import Observation
import SwiftUI

/// One navigable location inside a book check finding.
public struct BookFindingPlace: Equatable, Sendable {
    public let spread: String?
    public let cover: Bool
    public let page: String?
    public let place: String?
    public let box: String?
    public let path: String?
    public let line: Int?
    public let column: Int?

    public init(spread: String? = nil, cover: Bool = false, page: String? = nil, place: String? = nil,
                box: String? = nil, path: String? = nil, line: Int? = nil, column: Int? = nil) {
        (self.spread, self.cover, self.page, self.place, self.box, self.path, self.line, self.column) =
            (spread, cover, page, place, box, path, line, column)
    }

    /// How the place reads in the list: "Pages 16–17 · Full-bleed photo · right page".
    public var text: String {
        var parts: [String] = []
        if let place, !place.isEmpty { parts.append(place) } else if cover { parts.append("Cover") }
        if let page, !page.isEmpty { parts.append("\(page) page") }
        return parts.joined(separator: " · ")
    }
}

/// One book check finding for display in the findings popover or sheet.
public struct BookFinding: Equatable, Sendable {
    public enum Severity: String, Equatable, Sendable { case error, warning }

    public let severity: Severity
    public let message: String
    public let count: Int
    public let fileText: String?
    /// What to do about it.
    public let suggestion: String?
    public let places: [BookFindingPlace]

    public init(severity: Severity, message: String, count: Int, fileText: String? = nil, suggestion: String? = nil, places: [BookFindingPlace] = []) {
        (self.severity, self.message, self.count, self.fileText, self.suggestion, self.places) = (severity, message, count, fileText, suggestion, places)
    }

    /// What stands below the message.
    public var notes: [String] { [fileText, suggestion].compactMap { $0 }.filter { !$0.isEmpty } }
    /// The places that can be listed: those with something to say.
    public var namedPlaces: [BookFindingPlace] { places.filter { !$0.text.isEmpty } }
}

/// Observable state and ‹ › stepper for the book check's findings list.
@MainActor @Observable
public final class FindingsState {
    public static let shownPlaces = 6
    public static let shownFindings = 50

    public let findings: [BookFinding]
    public private(set) var currentIndex = -1
    @ObservationIgnored public var onGo: (BookFindingPlace, _ close: Bool) -> Void

    private let stops: [(finding: BookFinding, place: BookFindingPlace?)]

    public init(findings: [BookFinding], onGo: @escaping (BookFindingPlace, Bool) -> Void) {
        self.findings = findings
        self.onGo = onGo
        var all: [(BookFinding, BookFindingPlace?)] = []
        for finding in findings {
            if finding.places.isEmpty {
                all.append((finding, nil))
            } else {
                for place in finding.places { all.append((finding, place)) }
            }
        }
        stops = all
    }

    public var stepCount: Int { stops.count }
    /// Neither goes on past its end.
    public var canStepBack: Bool { !stops.isEmpty && currentIndex != 0 }
    public var canStepForward: Bool { !stops.isEmpty && currentIndex != stops.count - 1 }

    public var positionText: String {
        currentIndex < 0 ? "" : "\(currentIndex + 1) of \(stops.count)"
    }

    public var summary: String {
        let errors = findings.filter { $0.severity == .error }.reduce(0) { $0 + $1.count }
        let warnings = findings.filter { $0.severity == .warning }.reduce(0) { $0 + $1.count }
        guard !findings.isEmpty else { return "No issues" }
        return [
            errors > 0 ? "\(errors) error\(errors == 1 ? "" : "s")" : nil,
            warnings > 0 ? "\(warnings) warning\(warnings == 1 ? "" : "s")" : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }

    public func step(forward: Bool) {
        guard forward ? canStepForward : canStepBack else { return }
        if currentIndex < 0 {
            currentIndex = forward ? 0 : stops.count - 1
        } else {
            currentIndex += forward ? 1 : -1
        }
        if let place = stops[currentIndex].place { onGo(place, false) }
    }

    public func goToFirstPlace() {
        for finding in findings.prefix(Self.shownFindings) {
            if let place = finding.namedPlaces.first { return onGo(place, true) }
        }
    }
}

/// Cross-platform SwiftUI Book Check findings popover/sheet content.
public struct FindingsContentView: View {
    public static let width: CGFloat = 400
    public let state: FindingsState

    public init(state: FindingsState) { self.state = state }

    public var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 4) {
                    Text("Book check")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    Button("‹") { state.step(forward: false) }
                        .controlSize(.small)
                        .disabled(!state.canStepBack)
                        .help("Previous finding")
                        .accessibilityLabel("Previous finding")
                    Text(state.positionText)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 38)
                    Button("›") { state.step(forward: true) }
                        .controlSize(.small)
                        .disabled(!state.canStepForward)
                        .help("Next finding")
                        .accessibilityLabel("Next finding")
                }

                Text(state.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if state.findings.isEmpty {
                    Text("Nothing to fix: the book is ready to export.")
                        .font(.footnote)
                }

                ForEach(Array(state.findings.prefix(FindingsState.shownFindings).enumerated()), id: \.offset) { _, finding in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: finding.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(finding.severity == .error ? Color.red : Color.orange)
                                .accessibilityLabel(finding.severity == .error ? "Error" : "Warning")
                            Text(finding.message)
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        ForEach(finding.notes, id: \.self) { note in
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 18)
                        }

                        let named = finding.namedPlaces, shown = Array(named.prefix(FindingsState.shownPlaces))
                        ForEach(Array(shown.enumerated()), id: \.offset) { _, place in
                            Button { state.onGo(place, true) } label: {
                                Text(place.text)
                                    .font(.caption)
                                    .foregroundStyle(.tint)
                                    .multilineTextAlignment(.leading)
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 18)
                        }

                        let extra = named.count - shown.count
                        if extra > 0 {
                            Text("and \(extra) more places")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 18)
                        }
                    }
                }

                let hidden = state.findings.count - FindingsState.shownFindings
                if hidden > 0 {
                    Text("and \(hidden) more — use ‹ › above to step through every finding")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 14)
            .padding(.horizontal, 14)
            .frame(width: Self.width, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: Self.width)
        .frame(maxHeight: 460)
        .background(popoverBackground)
    }

    private var popoverBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
}
