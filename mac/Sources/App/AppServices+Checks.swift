#if !IMAGEFLOW_RELEASE
import AppKit
import ImageFlowAgentTools
import ImageFlowAppSupport
import ImageFlowOpenBook
import ImageFlowPhotosLibrary
import ImageFlowPictures
import ImageFlowSettings
import ImageFlowSyncSchedule
import ImageFlowUI
import Synchronization

/// What a check is told of the app, and what it answers for the user.
@MainActor
final class CheckRecord {
    /// What was handed to other programs, or would have been: addresses and paths.
    private(set) var handed: [String] = []
    func note(_ what: String) { handed.append(what) }
    /// What was copied, as the user's pasteboard is left alone.
    private(set) var copied: [String] = []
    func copy(_ text: String) { copied.append(text) }
    /// The places that are chosen where the app asks for one. Without one it is told that the user cancelled.
    var places: [AppPorts.Purpose: URL] = [:]
    /// In place of the user's Trash. Without one nothing can be moved there.
    nonisolated let trash = Mutex<URL?>(nil)
}

extension AppServices {
    /// For a check: it is answered by its `record`, and has nothing of the user and of the user's programs. Where it names no folder of its own it gets one in its work folder.
    static func check(_ run: AppRun, launch: DocumentLaunch, options: LaunchOptions) -> AppServices {
        let record = CheckRecord(), ports = AppPorts(.check(record, isSeen: run["IMAGEFLOW_VISIBLE"] == "1"), isAttended: false)
        let home = run.folder("IMAGEFLOW_TEST_HOME") ?? FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-no-home-" + UUID().uuidString, isDirectory: true)
        let agents = AgentApps(home: home, applications: [home.appendingPathComponent("Applications", isDirectory: true)], shell: nil)
        let lightroom = Bundle.main.resourceURL.map { resources in
            LightroomApp(resources: resources, home: home) { program, arguments in
                // It never runs in a check, and opening it is only noted.
                guard program.hasSuffix("/open") else { return false }
                await record.note(arguments.joined(separator: " "))
                return true
            }
        }
        let caches = run.folder("IMAGEFLOW_PREVIEW_CACHE").map(AppCaches.init) ?? .ofUser, templates = launch.settings.appendingPathComponent("Trash", isDirectory: true)
        var timing = SyncTiming()
        // Checks need not wait a minute each time.
        if let poll = run["IMAGEFLOW_SYNC_POLL"].flatMap(TimeInterval.init) { (timing.activePoll, timing.poll) = (poll, poll) }
        let settings = NativeSettings.ofApp(launch.settings)
        return AppServices(
            launch: launch, options: options, settings: settings, ports: ports,
            otherApps: OtherApps(agents: agents, lightroom: lightroom, claude: { agents.application(of: .claude) }, open: { file, _ in record.note(file.path) }),
            windows: WindowServices(
                ports: ports, preferences: PanelPreferences(), photos: FakePhotosLibrary.chosen(by: run.environment) ?? SystemPhotos.library(asksForAccess: false), lightroom: nil,
                // The tests in the app draw smaller ones (ImageFlowApp.xctestplan): most of their time goes into the previews.
                previews: .init(folder: caches.folder("previews"), width: run["IMAGEFLOW_PREVIEW_WIDTH"].flatMap(Int.init) ?? PreviewCache.fullWidth),
                trash: { file in
                    guard let bin = record.trash.withLock({ $0 }) else { throw CocoaError(.featureUnsupported) }
                    try FileManager.default.moveItem(at: file, to: bin.appendingPathComponent(file.lastPathComponent))
                }, keepsWindows: false, notices: WorkNotices(settings, ports)),
            caches: caches,
            pictures: PicturePlaces(userData: run.folder("IMAGEFLOW_USER_DATA") ?? options.work.appendingPathComponent("user", isDirectory: true), caches: nil, adoptsOlder: false, looksUpPlaces: false),
            drafts: run.folder("IMAGEFLOW_DRAFT_STORE"),
            trashTemplate: { folder in
                try FileManager.default.createDirectory(at: templates, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: folder, to: templates.appendingPathComponent(folder.lastPathComponent + "-" + UUID().uuidString))
            },
            syncTiming: timing, updates: .ofRun(run), isOfUser: false, changesPages: run["IMAGEFLOW_TEST_PROBE"].map(TestPages.changing(probe:)), canSyncThroughFolder: true, record: record)
    }
}

extension AppPorts.Actions {
    /// Nobody answers a panel, and nothing is opened. Alerts are shown, as a check presses their buttons, but not those that only say something: they would stay. `isSeen`: whoever watches hears it, too.
    static func check(_ record: CheckRecord, isSeen: Bool) -> Self {
        var actions = live
        actions.chooseFolder = { asked, _, answer in answer(record.places[asked.purpose].map { [$0] }) }
        actions.chooseSavePlace = { asked, _, answer in answer(record.places[asked.purpose]) }
        actions.openOutside = { handing in
            record.note(handing.words)
            return true
        }
        actions.showNews = { _, _ in }
        // Nothing of a check comes out of a printer, nor is a panel left open.
        actions.print = { asked, _, ended in
            record.note("print \(asked.title), \(asked.document.pageCount) pages")
            ended(.printed)
        }
        // macOS is never asked, and shows nothing.
        actions.mayNotify = { _, answer in answer(false) }
        actions.notify = { _, notice in record.note("notification " + notice.title) }
        (actions.takeDownNotices, actions.watchNotices) = ({}, { _ in })
        // A check chooses from it, without a menu over what the user is doing.
        actions.popUp = { _, _, _ in }
        actions.copy = record.copy
        if !isSeen { (actions.beep, actions.activate) = ({}, {}) }
        return actions
    }
}
#endif
