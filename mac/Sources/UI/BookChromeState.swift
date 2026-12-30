import CoreGraphics
import Foundation
import ImageFlowSyncSetup
import Observation

/// Observable state of a book window's shared chrome: toolbar availability, zoom readout, panel modes,
/// status line, background task progress, book-check badge and sync status.
///
/// Platform-independent (`Observation` + `ImageFlowSyncSetup` only) so both macOS and a future iPadOS
/// shell bind to the same workspace state.
@MainActor @Observable
public final class BookChromeState {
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

    /// Measured geometry of key status-bar elements in the status bar's own top-left SwiftUI coordinate space.
    public struct StatusBarGeometry: Equatable, Sendable {
        public var assetsToggle: CGRect = .zero
        public var statusField: CGRect = .zero
        public var spinner: CGRect = .zero
        public var badge: CGRect = .zero
        public init() {}
    }

    // MARK: - Status bar state

    /// The editing hint shown while nothing is selected and no other status message occupies the bar.
    public static let selectionHint = "Click a photo or text to edit"

    /// The last reported status message, shown whenever no problem or active task takes precedence.
    public var reportedStatus = "Starting the editor…"
    /// A persistent problem shown ahead of every report and active task.
    public var problem: String?
    /// The user has said that this book of ImageFlow 1.1 is not to be converted, so it cannot be edited (`ConversionQuestionState`).
    public var isClosedToEditing = false
    public static let closedToEditing = "Not Editable. Convert Book…"
    /// Whether quiet background work is running (renders, layout tiles, queued edits).
    public var isBusy = false
    /// Active foreground task progress (export or photo preview loading).
    public var activeTask: TaskProgress?
    /// Quiet notice at the trailing edge ("Editing the book in place", "Temporary copy…").
    /// For who develops the app: whether the book is a copy. Empty in a release build.
    public var editNotice = ""
    /// Selected spread's position ("Spread 3 of 17"), or empty when no spreads exist.
    public var spreadPosition = ""
    /// Book check badge; nil when no check has run or is running.
    public var checkBadge: CheckBadge?
    /// Sync status wording and optional transfer progress; nil when the book does not sync.
    public var syncWords: SyncWords?
    /// While agents may use the open books: the names of those that are connected. nil: they may not.
    public var agents: [String]?

    // MARK: - Workspace & toolbar chrome state

    /// Has the modes of the panels, which the bars only show.
    public let workspace: BookWorkspace
    public var sidebarMode: PanelMode { get { workspace.sidebarMode } set { workspace.sidebarMode = newValue } }
    public var inspectorMode: PanelMode { get { workspace.inspectorMode } set { workspace.inspectorMode = newValue } }
    public var assetsMode: PanelMode { get { workspace.assetsMode } set { workspace.assetsMode = newValue } }
    public var isFocusMode = false

    public var sidebarSavedWidth: CGFloat = 220
    public var inspectorSavedWidth: CGFloat = 280
    public var sidebarLastVisibleMode: PanelMode = .expanded
    public var inspectorLastVisibleMode: PanelMode = .expanded
    /// Whether split-view/inspector visibility transitions should animate (disabled on occluded windows or Reduce Motion).
    public var animatePanelTransitions = false

    public var canUndo = false
    public var canRedo = false
    public var zoomLabel = "Fit"
    public var isZoomFitted = true
    public var zoomTooltip = "The book fits the view"
    public var zoomApproximate = false
    public var canZoomOut = true
    public var canZoomIn = true
    public var isExporting = false
    public var canExportContent = false
    public var canExportCover = false
    public var canExportProof = false
    public var canPresent = false

    // MARK: - Measured layout (for Mac test hooks & popover anchoring)

    @ObservationIgnored public var statusGeometry = StatusBarGeometry()

    // MARK: - Actions

    @ObservationIgnored public var onToggleSidebar: () -> Void = {}
    @ObservationIgnored public var onChooseSidebarMode: (PanelMode) -> Void = { _ in }
    @ObservationIgnored public var onToggleInspector: () -> Void = {}
    @ObservationIgnored public var onChooseInspectorMode: (PanelMode) -> Void = { _ in }
    @ObservationIgnored public var onToggleAssets: () -> Void = {}
    @ObservationIgnored public var onChooseAssetsMode: (PanelMode) -> Void = { _ in }
    @ObservationIgnored public var onUndo: () -> Void = {}
    @ObservationIgnored public var onRedo: () -> Void = {}
    @ObservationIgnored public var onZoomOut: () -> Void = {}
    @ObservationIgnored public var onZoomFit: () -> Void = {}
    @ObservationIgnored public var onZoomIn: () -> Void = {}
    @ObservationIgnored public var onExportClick: () -> Void = {}
    @ObservationIgnored public var onExportContent: () -> Void = {}
    @ObservationIgnored public var onExportCover: () -> Void = {}
    @ObservationIgnored public var onExportProof: () -> Void = {}
    @ObservationIgnored public var onPresent: () -> Void = {}
    @ObservationIgnored public var onToggleFocusMode: () -> Void = {}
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
    public var displayedStatus: String { problem ?? activeTask?.text ?? reportedStatus }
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
        if reportedStatus != message { reportedStatus = message }
    }

    public func setSelectionHint(_ visible: Bool) {
        if visible, reportedStatus.isEmpty || reportedStatus == Self.selectionHint || reportedStatus.hasPrefix("Preparing spread")
            || reportedStatus.hasPrefix("Rendering") {
            report(Self.selectionHint)
        } else if !visible, reportedStatus == Self.selectionHint {
            report("")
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
