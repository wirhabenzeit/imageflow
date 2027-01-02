import AppKit
import ImageFlowAppSupport
import ImageFlowOpenBook
import ImageFlowPhotosLibrary
import ImageFlowPictures
import ImageFlowSettings
import ImageFlowSyncCloudKit
import ImageFlowSyncSchedule
import ImageFlowTemplateBundles
import ImageFlowTemplateCompiler
import ImageFlowUI

/// What the app uses of the Mac, of the user's other programs and of the user's own choices. main.swift puts it together once, and hands it to the app delegate, which gives each window, document
/// and service only what that one needs. A check puts together another one (AppServices+Checks.swift, which is in no release). Nothing else looks up what kind of run this is.
@MainActor
struct AppServices {
    let launch: DocumentLaunch, options: LaunchOptions
    /// What the user has chosen. The only one of the app: whoever needs it is given it.
    let settings: NativeSettings
    let ports: AppPorts, otherApps: OtherApps, windows: WindowServices, caches: AppCaches
    /// Apple Photos, Lightroom Classic and the previews of the pictures: where they are kept.
    let pictures: PicturePlaces
    /// The folder with what is typed and not in the books yet. nil: each book that is opened has one of its own, which goes with the app.
    let drafts: URL?
    /// Moves a template of the library to the Trash.
    let trashTemplate: @Sendable (URL) throws -> Void
    let syncTiming: SyncTiming
    let updates: AppUpdates.Source
    /// The books that are open come back with the next launch, and the system lists them: only in a run of the user's own.
    let isOfUser: Bool
    /// Changes what the pages of the books are answered; nil where they are shown as they are.
    let changesPages: PageAnswerFilter?
    /// The user may have books sync through a folder.
    let canSyncThroughFolder: Bool
    #if !IMAGEFLOW_RELEASE
    /// What a check is told, and says for the user; nil where there is a user.
    var record: CheckRecord?
    #endif
}

/// What the windows of books have in common.
@MainActor
final class WindowServices {
    let ports: AppPorts, preferences: PanelPreferences, photos: any PhotosLibraryPort
    /// Lightroom Classic on this Mac, with the plugin that the app brings; nil where it is not to be opened, nor anything installed.
    let lightroom: LightroomApp?
    let previews: PreviewPlaces
    let trash: @Sendable (URL) throws -> Void
    /// A window of a book that is open when the app quits may come back with the next launch.
    let keepsWindows: Bool
    let notices: WorkNotices
    /// Whether the app has asked, since it started, for a book that holds photos it could not read.
    var hasAskedForPhotos = false

    /// Where the previews are kept from one launch to the next, and how wide they are.
    struct PreviewPlaces { let folder: URL; var width = PreviewCache.fullWidth }

    init(ports: AppPorts, preferences: PanelPreferences, photos: any PhotosLibraryPort, lightroom: LightroomApp?, previews: PreviewPlaces, trash: @escaping @Sendable (URL) throws -> Void, keepsWindows: Bool, notices: WorkNotices) {
        self.notices = notices
        (self.ports, self.preferences, self.photos, self.lightroom, self.previews, self.trash, self.keepsWindows) = (ports, preferences, photos, lightroom, previews, trash, keepsWindows)
    }
}

/// The app's folders for what can be made again, which the system may clear.
struct AppCaches: Sendable {
    let root: URL
    func folder(_ name: String) -> URL { root.appendingPathComponent(name, isDirectory: true) }

    static let ofUser = AppCaches(root: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(Bundle.main.bundleIdentifier ?? "ImageFlow", isDirectory: true))

    /// The compiled templates of this Mac, for syncing a book: it sends what it has compiled, so that a device without a compiler can show the book. What another Mac has
    /// compiled goes into the cache of `BookTemplate`, which takes it where the compiler is the same.
    var compiledTemplates: PrecompiledTemplateBundles { PrecompiledTemplateBundles(cache: TemplateBundleCache(folder: folder("templates")), compiler: EsbuildTemplateCompiler.inApp().fingerprint) }
}

/// Where the pictures of all books are kept.
struct PicturePlaces {
    let userData: URL
    /// Apart from the rest, where the system may clear it; nil: in `userData`, too.
    let caches: URL?
    /// Takes along what the app before this one kept in `userData`.
    let adoptsOlder: Bool
    /// Asks Apple for the time zones of places.
    let looksUpPlaces: Bool
}

extension AppServices {
    /// For whoever works with the app, also with a development build of it.
    static func live(_ run: AppRun, launch: DocumentLaunch, options: LaunchOptions) -> AppServices {
        let isOfUser = BookDocumentController.isOfUser(launch, isCheck: run.isAsked, iCloud: CloudKitEntitlements.ofThisProcess()?.environment)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0], resources = Bundle.main.resourceURL
        let trash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
        var caches = AppCaches.ofUser, drafts = launch.copies == nil ? InlineDraftStore.folder(support: support, bundleIdentifier: Bundle.main.bundleIdentifier) : nil
        #if !IMAGEFLOW_RELEASE
        caches = run.folder("IMAGEFLOW_PREVIEW_CACHE").map(AppCaches.init) ?? caches
        drafts = run.folder("IMAGEFLOW_DRAFT_STORE") ?? drafts
        #endif
        let ports = AppPorts(.live, isAttended: true), lightroom = resources.map(LightroomApp.init(resources:)), settings = NativeSettings.ofApp(launch)
        return AppServices(
            launch: launch, options: options, settings: settings, ports: ports,
            otherApps: OtherApps(agents: .ofUser, lightroom: lightroom, claude: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") },
                                 open: { _ = try await NSWorkspace.shared.open([$0], withApplicationAt: $1, configuration: NSWorkspace.OpenConfiguration()) }),
            windows: WindowServices(ports: ports, preferences: PanelPreferences(.standard), photos: SystemPhotos.library(), lightroom: lightroom, previews: .init(folder: caches.folder("previews")), trash: trash,
                                    keepsWindows: !run.isAsked, notices: WorkNotices(settings, ports)),
            caches: caches,
            // What can be made again is the system's to clear and no part of a backup. An app that was given a folder keeps all of it there.
            pictures: PicturePlaces(userData: launch.userData, caches: launch.hasOwnFolder ? nil : caches.folder("pictures"), adoptsOlder: run.isRelease, looksUpPlaces: true),
            drafts: drafts, trashTemplate: trash, syncTiming: SyncTiming(), updates: .ofRun(run), isOfUser: isOfUser, changesPages: nil, canSyncThroughFolder: !run.isRelease)
    }
}
