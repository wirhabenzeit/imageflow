import AppKit
import ImageFlowUI
import SwiftUI

/// Hosts the cross-platform SwiftUI `FindingsContentView` inside an `NSPopover`.
@MainActor
final class FindingsViewController: NSViewController {
    private let state: FindingsState

    init(findings: [CheckFinding], go: @escaping (FindingPlace, Bool) -> Void) {
        let mapped = findings.map { finding in
            BookFinding(
                severity: finding.severity == "error" ? .error : .warning,
                message: finding.message,
                count: finding.count,
                fileText: finding.fileText,
                suggestion: finding.suggestion,
                places: finding.places.map {
                    BookFindingPlace(spread: $0.spread, cover: $0.cover == true, page: $0.page, place: $0.place,
                                     box: $0.box, path: $0.path, line: $0.line, column: $0.column)
                }
            )
        }
        state = FindingsState(findings: mapped) { place, close in
            go(FindingPlace(spread: place.spread, cover: place.cover ? true : nil, page: place.page, box: place.box,
                            place: place.place, path: place.path, line: place.line, column: place.column), close)
        }
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let host = NSHostingView(rootView: FindingsContentView(state: state))
        // The popover asks this controller for its size, which a hosting view does not set.
        host.sizingOptions = [.intrinsicContentSize]
        view = host
        preferredContentSize = host.fittingSize
    }

    /// The first place in the list, for checks.
    func clickFirstPlace() { state.goToFirstPlace() }
    /// The stepper's current position, for checks.
    var positionText: String { state.positionText }
    var stepCount: Int { state.stepCount }
    /// Moves the stepper forward or back, for checks.
    func clickStep(forward: Bool) { state.step(forward: forward) }
}
