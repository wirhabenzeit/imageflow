import Foundation
import ImageFlowLibrary
import ImageFlowSettings
import ImageFlowSyncSetup
import Observation

/// The panes of Settings, as tabs of its window.
public enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case general, sources, sync, agents
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var symbol: String {
        switch self { case .general: "gearshape"; case .sources: "photo.on.rectangle"; case .sync: "arrow.triangle.2.circlepath"; case .agents: "sparkles" }
    }
}

/// What the panes of Settings show and ask for (`SettingsPaneView`).
@MainActor @Observable
public final class AppSettingsState {
    public enum SyncChoice: String, CaseIterable, Sendable {
        case off, iCloud, folder
        public var title: String {
            switch self { case .off: "Off"; case .iCloud: "iCloud"; case .folder: "Folder" }
        }
        public init(_ setting: SyncSetting?) {
            switch setting { case nil: self = .off; case .iCloud: self = .iCloud; case .folder: self = .folder }
        }
    }

    /// The choices of the user as their file has them, which cannot be observed: read again after each of them.
    public struct Choices: Equatable, Sendable {
        public var appearance: AppAppearance = .system, showsBooksWithWebKit = false, syncAutomatically = true, keepOriginals = true, notifiesOfLongWork = false
        public init() {}
        public init(_ settings: NativeSettings) {
            (appearance, showsBooksWithWebKit, syncAutomatically) = (settings.appearance, settings.showsBooksWithWebKit, settings.syncAutomatically)
            (keepOriginals, notifiesOfLongWork) = (settings.keepOriginals, settings.notifiesOfLongWork)
        }
    }
    /// How the books and the template library sync.
    public struct Syncing: Equatable, Sendable {
        /// nil: they do not.
        public var setting: SyncSetting?
        public var standing = SyncStanding(nil, hasICloud: true, problem: nil, isConnected: nil, summary: .idle)
        public var canChooseICloud = false
        /// How the template library syncs, in words; nil while nothing does. It waits for the user while it `canSyncTemplatesHere`.
        public var templatesStatus: String?
        public var templatesHaveProblem = false, canSyncTemplatesHere = false
        public init() {}

        public var choice: SyncChoice { SyncChoice(setting) }
        public var isConfigured: Bool { setting != nil }
        public var folder: URL? { if case .folder(let folder)? = setting { folder } else { nil } }
    }
    public struct Agents: Equatable, Sendable {
        public var isOn = false, status = "Off", hasProblem = false
        public init() {}
        public init(isOn: Bool, status: String, hasProblem: Bool) { (self.isOn, self.status, self.hasProblem) = (isOn, status, hasProblem) }
    }

    private var kept = Choices()
    public var choices: Choices { get { _ = refusals; return kept } set { kept = newValue } }
    /// Read as a pane is drawn, which follows what of it can be observed.
    @ObservationIgnored public var readSyncing: () -> Syncing = { Syncing() }
    @ObservationIgnored public var readAgents: () -> Agents = { Agents() }
    public var syncing: Syncing { _ = refusals; return readSyncing() }
    public var agents: Agents { _ = refusals; return readAgents() }
    /// A control shows what was chosen in it at once. Where nothing came of that, all of them are drawn again with what there still is.
    private var refusals = 0
    public func showWhatIs() { refusals += 1 }

    // MARK: General
    public var version = ""
    /// What shows books until the app is opened again.
    public var isShowingBooksWithWebKit = false
    /// macOS shows the notifications that the user has turned on; nil: not known yet.
    public var areNoticesAllowed: Bool?
    var lacksPermissionForNotices: Bool { choices.notifiesOfLongWork && areNoticesAllowed == false }
    public let updates: UpdatesState

    // MARK: Sources (macOS)
    /// nil: not looked at yet.
    public var lightroom: LightroomFacts?
    public var lightroomIcon: URL?
    public var lightroomError: String?
    public var lightroomNotice: String?
    public var isLightroomBusy = false
    /// The access to the Photos library, by its name in `PhotosAccess`.
    public var photosAccess: String?
    public var photosIcon: URL?

    // MARK: Agent access (macOS)
    public var agentApps: [AgentAppRow] = []
    /// The app ImageFlow is being added to.
    public var addingTo: String?
    public var agentNotice: String?
    public var agentError: String?
    public var hasCopiedConfiguration = false

    // MARK: Sync
    /// A folder as the storage is for tests and development (docs/decisions/0012): a release build offers iCloud alone, and shows a folder only where one is set.
    public var canChooseFolder = true
    public var offersFolder: Bool { canChooseFolder || syncing.choice == .folder }

    // MARK: Actions
    @ObservationIgnored public var onSetAppearance: ((AppAppearance) -> Void)?
    @ObservationIgnored public var onSetShowsBooksWithWebKit: ((Bool) -> Void)?
    @ObservationIgnored public var onSetNotifies: ((Bool) -> Void)?
    /// The user wants to allow the notifications.
    @ObservationIgnored public var onAllowNotices: (() -> Void)?
    @ObservationIgnored public var onSource: ((SourceStatus.Action) -> Void)?
    @ObservationIgnored public var onAddAgent: ((String) -> Void)?
    @ObservationIgnored public var onCopyConfiguration: (() -> Void)?
    @ObservationIgnored public var onSyncWayOut: ((SyncWayOut) -> Void)?
    @ObservationIgnored public var onSyncTemplatesHere: (() -> Void)?
    @ObservationIgnored public var onSetAgents: ((Bool) -> Void)?
    @ObservationIgnored public var onChooseSync: ((SyncChoice) -> Void)?
    @ObservationIgnored public var onChangeFolder: (() -> Void)?
    @ObservationIgnored public var onSetAutomatically: ((Bool) -> Void)?
    @ObservationIgnored public var onSetKeepOriginals: ((Bool) -> Void)?
    @ObservationIgnored public var onManageSyncedBooks: (() -> Void)?

    public static let noticesTitle = "Notify when long work ends", allowNoticesTitle = "Allow Notifications…"
    public static let noticesNote = "When an export, a download or a sync that took a while ends and another app is in front. Notifications do not name the book."
    public static let noticesRefused = "macOS does not show notifications of ImageFlow."
    public static let webKitTitle = "Show books with WebKit"
    static let engineNote = "Quit ImageFlow and open it again to change this."

    public init(updates: UpdatesState? = nil) { self.updates = updates ?? UpdatesState() }
}
