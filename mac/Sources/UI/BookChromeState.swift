import Foundation
import ImageFlowSyncSetup
import Observation

/// Who has what the bars show of a book's work. The bars read it as they are drawn, so they follow what of it can be observed, and nothing is copied for them.
@MainActor
public protocol BookChromeSource: AnyObject {
    /// Whether quiet background work is running (renders, layout tiles, queued edits).
    var isBusy: Bool { get }
    /// Active foreground task progress (export or photo preview loading).
    var activeTask: BookChromeState.TaskProgress? { get }
    var isExporting: Bool { get }
    var canExportContent: Bool { get }
    /// Book check badge; nil when no check has run or is running.
    var checkBadge: BookChromeState.CheckBadge? { get }
    /// Sync status wording and optional transfer progress; nil when the book does not sync.
    var syncWords: SyncWords? { get }
    /// While agents may use the open books: the names of those that are connected. nil: they may not.
    var agents: [String]? { get }
}

/// Observable state of a book window's shared chrome: toolbar availability, zoom readout, panel modes,
/// status line, background task progress, book-check badge and sync status.
///
/// Platform-independent (`Observation` + `ImageFlowSyncSetup` only) so both macOS and a future iPadOS
/// shell bind to the same workspace state.
@MainActor @Observable
public final class BookChromeState {
    /// What the status line was last told: the words, and what of them the app acts on later.
    public enum Status: Equatable, Sendable {
        /// Nothing to say, as where the selection hint was taken back.
        case none
        /// Sheets are being drawn or opened. The selection hint replaces it once they are.
        case preparing(String)
        case selectionHint
        /// An edit was refused.
        case refusal(String)
        /// The book cannot be drawn with its template. It is taken back when that is mended.
        case drawingProblem(String)
        case message(String)

        public var text: String {
            switch self {
            case .none: ""
            case .selectionHint: BookChromeState.selectionHint
            case .preparing(let text), .refusal(let text), .drawingProblem(let text), .message(let text): text
            }
        }
    }
    public struct TaskProgress: Equatable, Sendable {
        public let text: String
        public let done: Int?
        public let total: Int?
        public let canCancel: Bool

        public init(text: String, done: Int? = nil, total: Int? = nil, canCancel: Bool = false) {
            (self.text, self.done, self.total, self.canCancel) = (text, done, total, canCancel)
        }
        public var isCounted: Bool { (total ?? 0) > 0 }
        public var countText: String { isCounted ? "\(done ?? 0)/\(total ?? 0)" : "" }
    }

    public struct CheckBadge: Equatable, Sendable {
        public let isChecking: Bool
        public let hasReport: Bool
        public let text: String
        public let errorCount: Int
        public let warningCount: Int
        public let isErrorState: Bool

        public init(isChecking: Bool, hasReport: Bool, text: String, errorCount: Int, warningCount: Int, isErrorState: Bool) {
            (self.isChecking, self.hasReport, self.text, self.errorCount, self.warningCount, self.isErrorState) =
                (isChecking, hasReport, text, errorCount, warningCount, isErrorState)
        }

        public var symbol: String {
            if !hasReport { return "ellipsis.circle" }
            if errorCount > 0 { return "xmark.octagon.fill" }
            if warningCount > 0 || isErrorState { return "exclamationmark.triangle.fill" }
            return "checkmark.circle"
        }

        public var tooltip: String {
            isChecking ? "Checking the book…" : "Book check: click to see the findings"
        }
    }

    // MARK: - Status bar state

    /// The editing hint shown while nothing is selected and no other status message occupies the bar.
    public nonisolated static let selectionHint = "Click a photo or text to edit"

    /// The last reported status message, shown whenever no problem or active task takes precedence.
    public private(set) var reportedStatus = Status.message("Starting the editor…")
    /// A persistent problem shown ahead of every report and active task.
    public var problem: String?
    /// The user has said that this book of ImageFlow 1.1 is not to be converted, so it cannot be edited (`ConversionQuestionState`).
    public var isClosedToEditing = false
    public static let closedToEditing = "Not Editable. Convert Book…"
    /// Quiet notice at the trailing edge ("Editing the book in place", "Temporary copy…").
    /// For who develops the app: whether the book is a copy. Empty in a release build.
    public var editNotice = ""
    /// Selected spread's position ("Spread 3 of 17"), or empty when no spreads exist.
    public var spreadPosition = ""

    public weak var source: (any BookChromeSource)?
    public var isBusy: Bool { source?.isBusy ?? false }
    public var activeTask: TaskProgress? { source?.activeTask }
    public var isExporting: Bool { source?.isExporting ?? false }
    public var canExportContent: Bool { source?.canExportContent ?? false }
    public var checkBadge: CheckBadge? { source?.checkBadge }
    public var syncWords: SyncWords? { source?.syncWords }
    public var agents: [String]? { source?.agents }

    // MARK: - Workspace & toolbar chrome state

    /// Has the modes of the panels, which the bars only show.
    public let workspace: BookWorkspace
    public var sidebarMode: PanelMode { get { workspace.sidebarMode } set { workspace.sidebarMode = newValue } }
    public var inspectorMode: PanelMode { get { workspace.inspectorMode } set { workspace.inspectorMode = newValue } }
    public var assetsMode: PanelMode { get { workspace.assetsMode } set { workspace.assetsMode = newValue } }
    public var isFocusMode: Bool { workspace.isFocusMode }

    public var canUndo = false
    public var canRedo = false
    public var zoomLabel = "Fit"
    public var isZoomFitted = true
    public var zoomTooltip = "The book fits the view"
    public var zoomApproximate = false
    public var canZoomOut = true
    public var canZoomIn = true
    public var canPresent = false

    // MARK: - Actions

    @ObservationIgnored public var onToggleAssets: () -> Void = {}
    @ObservationIgnored public var onChooseAssetsMode: (PanelMode) -> Void = { _ in }
    @ObservationIgnored public var onCancelTask: () -> Void = {}
    @ObservationIgnored public var onShowFindings: () -> Void = {}
    @ObservationIgnored public var onShowAgents: () -> Void = {}
    @ObservationIgnored public var onConvert: () -> Void = {}
    @ObservationIgnored public var onClickSync: () -> Void = {}
    @ObservationIgnored public var onCancelTransfer: () -> Void = {}
    @ObservationIgnored public var onManageSyncedBooks: () -> Void = {}
    @ObservationIgnored public var onShowSyncSettings: () -> Void = {}
    @ObservationIgnored public var onStopSyncing: () -> Void = {}

    public init(workspace: BookWorkspace? = nil) { self.workspace = workspace ?? BookWorkspace() }

    // MARK: - Derived strings & availability

    public var assetsVisible: Bool { assetsMode != .hidden }
    public var assetsTooltip: String { (assetsVisible ? "Hide" : "Show") + " the photos, texts and files of the book (⌥⌘3)" }
    public var agentsTooltip: String { agents.map { $0.isEmpty ? "No agent connected" : "Connected: " + $0.joined(separator: ", ") } ?? "" }
    public var displayedStatus: String { problem ?? activeTask?.text ?? reportedStatus.text }
    /// Whether the line shows just this, and neither a problem nor a task in front of it.
    public func shows(_ status: Status) -> Bool { problem == nil && activeTask == nil && reportedStatus == status }
    public var showsSpinner: Bool { isBusy && activeTask == nil }

    public var canExport: Bool { isExporting || canExportContent }
    public var sidebarTooltip: String { "Sidebar: \(sidebarMode.title) (⌃⌘S)" }
    public var inspectorTooltip: String { "Inspector: \(inspectorMode.title) (⌥⌘I)" }
    public var undoTooltip: String { canUndo ? "Undo (⌘Z)" : "Nothing to Undo" }
    public var redoTooltip: String { canRedo ? "Redo (⇧⌘Z)" : "Nothing to Redo" }
    public var exportTooltip: String { isExporting ? "Export: cancel" : "Export PDF (⌘E)" }
    public var presentationTooltip: String { "Presentation (⇧W)" }
    public var focusTooltip: String { isFocusMode ? "Leave Focus Mode (⌥⌘0)" : "Focus Mode (⌥⌘0)" }

    public func report(_ message: String) {
        // The same words again leave what they are.
        if reportedStatus.text != message { reportedStatus = message.isEmpty ? .none : .message(message) }
    }
    public func report(_ status: Status) {
        if reportedStatus != status { reportedStatus = status }
    }

    public func setSelectionHint(_ visible: Bool) {
        switch reportedStatus {
        case .none where visible, .preparing where visible: report(.selectionHint)
        case .selectionHint where !visible: report(.none)
        default: break
        }
    }

    public static func makeZoomTooltip(fitted: Bool, hasSheetWidth: Bool, approximate: Bool) -> String {
        var tip = fitted ? "The book fits the view" : "Return to Fit (⌘9)"
        if hasSheetWidth {
            tip += "\n100% is the printed size on this display"
            if approximate {
                tip += " (approximate: the display reports no size, so 72 points per inch is assumed)"
            }
        } else {
            tip += "\nPercentages are relative to Fit until the book's print size is known"
        }
        return tip
    }
}
