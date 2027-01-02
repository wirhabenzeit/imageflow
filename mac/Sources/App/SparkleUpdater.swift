import Foundation
import ImageFlowBook
import ImageFlowConcurrency
import ImageFlowSettings
import ImageFlowUI
import ImageFlowUpdates
import Sparkle

/// Sparkle, without any window of its own: it looks for updates by its own schedule or when asked, in the signed appcast of the user's channel, and downloads, verifies and installs
/// them (mac/Info.plist has its settings). What the user sees of it, and whether a release may be taken, is `AppUpdater`'s.
@MainActor
final class SparkleUpdater: NSObject, UpdateEngine, SPUUserDriver, SPUUpdaterDelegate {
    private let base: URL, team: String?, isUsersApp: Bool
    weak var owner: AppUpdater?
    private lazy var updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)

    /// One look for an update, from `mayPerform` to `didFinishUpdateCycleFor`.
    private struct Look {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-update-" + UUID().uuidString, isDirectory: true)
        var version = ""
        /// Why it ends, where that is not Sparkle's to say.
        var problem: UpdateError?
        var length: UInt64 = 0, received: UInt64 = 0
        /// An update of an earlier run was still waiting, and was called off.
        var isRepeated = false
    }
    private var current: Look?
    /// The app's own look into the archive (`ArchiveCheck`), which goes on while Sparkle unpacks it.
    private var verification: (folder: URL, task: Task<Void, any Error>)? {
        didSet {
            guard verification == nil else { return }
            let waiting = waitingForVerification
            waitingForVerification = []
            for one in waiting { one.resume() }
        }
    }
    /// Those who wait in `verified`, until what comes of the check is done with Sparkle, too.
    private var waitingForVerification: [CheckedContinuation<Void, Never>] = []
    /// The end of a session that is none of `current`'s.
    private var ending: FirstAnswer<Void>?
    /// Starts what is ready. Without an answer, it is installed when the app ends, and not opened.
    private var answer: ((SPUUserUpdateChoice) -> Void)?
    private var installing: FirstAnswer<Void>?
    private var wasRepeated = false

    /// `base`: of the feeds. `team`: whose Developer ID an update must have.
    init(base: URL, team: String?, isUsersApp: Bool) { (self.base, self.team, self.isUsersApp) = (base, team, isUsersApp) }

    // MARK: UpdateEngine

    func start(automatic: Bool) throws {
        // Sparkle keeps this in the app's preferences. The user's choice is in the app's own settings, and counts at every start.
        updater.automaticallyChecksForUpdates = automatic
        try updater.start()
    }
    func set(automatic: Bool) { updater.automaticallyChecksForUpdates = automatic }

    func look() async throws {
        // One that was given up a moment ago may still be ending, and Sparkle asks at the start whether its helper runs.
        // `sessionInProgress` cannot be observed, but Sparkle tells its delegate of every end.
        let limit = ContinuousClock.now + .seconds(5)
        while current == nil, updater.sessionInProgress, .now < limit {
            let ended = ending ?? FirstAnswer<Void>()
            ending = ended
            try? await FirstAnswer.answer(by: limit) { try await ended.answer() }
            if ending === ended { ending = nil }
            try Task.checkCancellation()
        }
        guard current == nil else { return }
        guard !updater.sessionInProgress else { throw UpdateError.feed("Sparkle is still busy.") }
        updater.checkForUpdates()
    }

    var isVerifying: Bool { verification != nil }
    func verified() async { while verification != nil { await withCheckedContinuation { waitingForVerification.append($0) } } }

    func install() async {
        guard let answer else { return }
        self.answer = nil
        // Sparkle's helper has to know that the app is to open again before the app ends. If it does not answer, the update is installed all the same.
        let begun = FirstAnswer<Void>()
        installing = begun
        answer(.install)
        try? await FirstAnswer.answer(within: .seconds(20)) { try await begun.answer() }
    }
    private func sessionEnded() {
        ending?.end(.success(()))
        ending = nil
    }
    private func hasBegun() {
        installing?.end(.success(()))
        installing = nil
    }

    // MARK: What Sparkle looks for, and how that ends

    private var channel: UpdateChannel { owner?.state.channel ?? .stable }
    func feedURLString(for updater: SPUUpdater) -> String? {
        let url = Appcast.address(base, channel)
        return Appcast.mayRequest(url, isUsersApp: isUsersApp) ? url.absoluteString : nil
    }
    func allowedChannels(for updater: SPUUpdater) -> Set<String> { Appcast.allowed(channel) }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard let owner else { throw UpdateError.feed("The app ends.") }
        try owner.began()
        current = Look()
        // Whoever waits for the end of another need not any more: there is a look.
        sessionEnded()
    }
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        current?.version = item.displayVersionString
        // The name that mac/appcast.mjs gives it.
        do { try owner?.mayTake(item.displayVersionString, carriesImport: item.propertiesDictionary["imageflow:legacyImport"] as? String == "true") } catch let error as UpdateError {
            current?.problem = error
            throw error
        }
    }
    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }
    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool { false }

    /// The one end of every look, by the schedule or not, and of one whose update was ready.
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        hasBegun()
        sessionEnded()
        // None was begun: `mayPerform` refused it.
        guard let look = current else { return }
        (current, answer) = (nil, nil)
        // Not before the check of the archive has ended, which would make the folder again.
        let task = verification?.task
        if look.problem == nil { verification = nil }
        Task { [folder = look.folder] in
            _ = await task?.result
            await offMain(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
        }
        // Asked for, so that Sparkle forgets that it was told to skip that version.
        if look.isRepeated, !wasRepeated {
            wasRepeated = true
            return updater.checkForUpdates()
        }
        wasRepeated = false
        owner?.ended(look.problem ?? error.flatMap(Self.problem))
    }
    /// nil: there is no update.
    private static func problem(_ error: any Error) -> UpdateError? {
        // From the outside in: what installing it failed of is inside.
        let chain = Array(sequence(first: error as NSError) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }.prefix(5)), first = chain[0]
        if first.domain == SUSparkleErrorDomain, first.code == Int(SUError.noUpdateError.rawValue) {
            guard let item = first.userInfo[SPULatestAppcastItemFoundKey] as? SUAppcastItem, !item.minimumOperatingSystemVersionIsOK, let minimum = item.minimumSystemVersion,
                  (first.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.int32Value == SPUNoUpdateFoundReason.systemIsTooOld.rawValue else { return nil }
            return .withheld(AppUpdater.needsSystem(item.displayVersionString, minimum))
        }
        let words = "Sparkle: " + chain.map { "\($0.localizedDescription) (\($0.code))" }.joined(separator: " ")
        // Its numbers from 3000 to 3999 are about signatures, of the feed too, and the archive.
        return chain.contains { $0.domain == SUSparkleErrorDomain && (3000..<4000).contains($0.code) } ? .refused(words) : .feed(words)
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        guard let look = current, let id = Bundle.main.bundleIdentifier, let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let signature = (item.propertiesDictionary["enclosure"] as? [String: Any])?["sparkle:edSignature"] as? String ?? "", key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        let release = ArchiveCheck.Release(version: item.displayVersionString, build: item.versionString, minimumSystemVersion: item.minimumSystemVersion ?? "", size: item.contentLength, edSignature: signature)
        let check = ArchiveCheck(release, publicKey: key, bundleID: id, team: team), folder = look.folder
        let copies = check.copies(from: caches.appendingPathComponent(id + "/org.sparkle-project.Sparkle/PersistentDownloads", isDirectory: true), to: folder)
        // It waits for ditto and reads the whole archive: not on a thread of Swift's tasks.
        verification = (folder, Task.detached(priority: .userInitiated) {
            #if !IMAGEFLOW_RELEASE
            await UpdateFixture.current?.holdVerification()
            #endif
            try await offMain { try check.verify(copies, in: folder) }
        })
        owner?.downloading(nil)
    }

    // MARK: SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest) async -> SUUpdatePermissionResponse { SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false) }
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}
    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        // One of an earlier run that waits to be installed goes, as it is not known whether the check of the archive was through with it. Then it is looked for anew.
        guard state.stage == .notDownloaded else {
            current?.isRepeated = true
            return reply(.skip)
        }
        reply(.install)
    }
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}
    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showDownloadInitiated(cancellation: @escaping () -> Void) { owner?.downloading(nil) }
    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) { current?.length = length }
    func showDownloadDidReceiveData(ofLength length: UInt64) {
        guard var now = current else { return }
        now.received += length
        current = now
        // Not more often than it can be seen.
        if now.length > 0, now.received * 100 / now.length != (now.received - length) * 100 / now.length { owner?.downloading(min(1, Double(now.received) / Double(now.length))) }
    }
    func showDownloadDidStartExtractingUpdate() { owner?.downloading(nil) }
    func showExtractionReceivedProgress(_ progress: Double) {}
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard let look = current, let verification else {
            current?.problem = .refused("The download was not looked at.")
            return reply(.skip)
        }
        // Sparkle's helper may end meanwhile: this look is over then, another may have begun, and `reply` leads nowhere.
        func isStillMine() -> Bool { current?.folder == look.folder }
        Task {
            do { try await verification.task.value } catch {
                guard isStillMine() else { return }
                current?.problem = error as? UpdateError ?? .refused(error.localizedDescription)
                reply(.skip)
                // The app may be waiting to end (`verified`), and Sparkle's helper would then install it. The skip goes to the helper as a message that nothing answers, and Sparkle
                // ends its session without waiting for it, so there is only time to give it.
                try? await Task.sleep(for: .seconds(1))
                if self.verification?.folder == look.folder { self.verification = nil }
                return
            }
            guard isStillMine() else { return }
            answer = reply
            owner?.ready(look.version)
            self.verification = nil
        }
    }
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) { hasBegun() }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func dismissUpdateInstallation() {}
}
