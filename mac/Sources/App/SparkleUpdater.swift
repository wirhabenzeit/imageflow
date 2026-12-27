import Foundation
import ImageFlowUpdates
import Sparkle

/// Has Sparkle download, verify and install one release: the one that `AppUpdater` chose from the JSON feed. Sparkle takes an update only from an appcast on a server, so it reads the one that is
/// published beside the release's JSON, and may go on only if that says exactly what the JSON says. It shows nothing by itself, and never looks for updates by itself (mac/Info.plist).
@MainActor
final class SparkleUpdater: NSObject, UpdateInstaller, SPUUserDriver, SPUUpdaterDelegate {
    private let base: URL, team: String?
    private lazy var updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
    private var isStarted = false

    /// What is being done; nil while nothing is.
    private struct Work {
        let release: UpdateRelease, progress: @MainActor (Double?) -> Void, done: CheckedContinuation<Void, any Error>
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-update-" + UUID().uuidString, isDirectory: true)
        /// The app's own look into the archive (`ArchiveCheck`), which goes on while Sparkle unpacks it.
        var verification: Task<Void, any Error>?
        /// That failed, and Sparkle was told: it gives up now, and why is still to be said.
        var isRefused = false
        var length: UInt64 = 0, received: UInt64 = 0
    }
    private var work: Work?
    /// Starts what is ready. Without an answer, it is installed when the app ends, and not opened.
    private var answer: ((SPUUserUpdateChoice) -> Void)?
    private var installing: CheckedContinuation<Void, Never>?
    /// What was ready is gone.
    var onLost: () -> Void = {}

    /// `base`: of the feed. `team`: whose Developer ID an update must have.
    init(base: URL, team: String?) { (self.base, self.team) = (base, team) }

    // MARK: UpdateInstaller

    var isVerifying: Bool { work?.verification != nil }

    func prepare(_ release: UpdateRelease, progress: @escaping @MainActor (Double?) -> Void) async throws {
        guard work == nil, answer == nil else { throw UpdateError.feed("Another update is under way.") }
        if !isStarted { try updater.start() }
        isStarted = true
        // One that was given up a moment ago may still be ending.
        for _ in 0..<50 where updater.sessionInProgress { try await Task.sleep(for: .milliseconds(100)) }
        guard !updater.sessionInProgress else { throw UpdateError.feed("Sparkle is still busy.") }
        try await withCheckedThrowingContinuation { done in
            work = Work(release: release, progress: progress, done: done)
            updater.checkForUpdates()
        }
    }

    func install() async {
        guard let answer else { return }
        self.answer = nil
        // Sparkle's helper has to know that the app is to open again before the app ends. If it does not answer, the update is installed all the same.
        let late = Task { try? await Task.sleep(for: .seconds(20)); if !Task.isCancelled { hasBegun() } }
        await withCheckedContinuation { installing = $0; answer(.install) }
        late.cancel()
    }
    private func hasBegun() {
        installing?.resume()
        installing = nil
    }

    private func finish(_ problem: (any Error)?) {
        guard let work else { return }
        self.work = nil
        // Not before the check of the archive has ended, which would make the folder again.
        let (folder, verification) = (work.folder, work.verification)
        Task.detached {
            _ = await verification?.result
            try? FileManager.default.removeItem(at: folder)
        }
        if let problem { work.done.resume(throwing: problem) } else { work.done.resume() }
    }

    // MARK: What Sparkle may take

    /// Whether the appcast's item is the chosen release and nothing more.
    private func isChosen(_ item: SUAppcastItem) -> Bool {
        guard let release = work?.release, let enclosure = item.propertiesDictionary["enclosure"] as? [String: Any] else { return false }
        return item.versionString == release.build && item.displayVersionString == release.version && item.fileURL == release.url && item.contentLength == UInt64(release.size)
            && item.minimumSystemVersion == release.minimumSystemVersion && enclosure["sparkle:edSignature"] as? String == release.edSignature && item.installationType == "application"
            && item.channel == nil && !item.isInformationOnlyUpdate && !item.isDeltaUpdate && (item.deltaUpdates ?? [:]).isEmpty
    }
    private static let notChosen = UpdateError.refused("The appcast does not say what the feed says.")

    func feedURLString(for updater: SPUUpdater) -> String? {
        guard let release = work?.release else { return nil }
        let url = UpdateFeed.appcast(base, release.version)
        return FeedReader.mayRequest(url) ? url.absoluteString : nil
    }
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws { if work == nil || updateCheck != .updates { throw UpdateError.refused("No update was chosen.") } }
    func bestValidUpdate(in appcast: SUAppcast, for updater: SPUUpdater) -> SUAppcastItem? { appcast.items.count == 1 ? appcast.items.first(where: isChosen) ?? .empty() : .empty() }
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws { if !isChosen(item) { throw Self.notChosen } }
    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }
    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool { false }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        guard let work, let id = Bundle.main.bundleIdentifier, let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let check = ArchiveCheck(work.release, bundleID: id, team: team), folder = work.folder
        let copies = check.copies(from: caches.appendingPathComponent(id + "/org.sparkle-project.Sparkle/PersistentDownloads", isDirectory: true), to: folder)
        self.work?.verification = Task.detached(priority: .userInitiated) {
            #if !IMAGEFLOW_RELEASE
            await UpdateFixture.current?.holdVerification()
            #endif
            try check.verify(copies, in: folder)
        }
        work.progress(nil)
    }

    // MARK: SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest) async -> SUUpdatePermissionResponse { SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false) }
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}
    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        // One of an earlier run that waits to be installed goes, as it is not known whether the check of the archive was through with it.
        guard state.stage == .notDownloaded, isChosen(item) else {
            reply(.skip)
            return finish(state.stage == .notDownloaded ? Self.notChosen : UpdateError.feed("An update of an earlier run was still waiting."))
        }
        reply(.install)
    }
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}
    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        // The feed has one, or this would not have been asked.
        finish(Self.notChosen)
    }
    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        // From the outside in: what installing it failed of is inside.
        let chain = Array(sequence(first: error as NSError) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }.prefix(5)), words = "Sparkle: " + chain.map { "\($0.localizedDescription) (\($0.code))" }.joined(separator: " ")
        // Its numbers from 3000 to 3999 are about the archive and its signature.
        finish(chain.contains { $0.domain == SUSparkleErrorDomain && (3000..<4000).contains($0.code) } ? UpdateError.refused(words) : UpdateError.feed(words))
        hasBegun()
    }
    func showDownloadInitiated(cancellation: @escaping () -> Void) { work?.progress(nil) }
    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) { work?.length = length }
    func showDownloadDidReceiveData(ofLength length: UInt64) {
        guard var now = work else { return }
        now.received += length
        work = now
        // Not more often than it can be seen.
        if now.length > 0, now.received * 100 / now.length != (now.received - length) * 100 / now.length { now.progress(min(1, Double(now.received) / Double(now.length))) }
    }
    func showDownloadDidStartExtractingUpdate() { work?.progress(nil) }
    func showExtractionReceivedProgress(_ progress: Double) {}
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard let work, let verification = work.verification else {
            reply(.skip)
            return finish(UpdateError.refused("The download was not looked at."))
        }
        // Sparkle's helper may end meanwhile: this work is over then (`finish`), another may have begun, and `reply` leads nowhere.
        func isStillMine() -> Bool { self.work?.folder == work.folder }
        Task {
            do { try await verification.value } catch {
                guard isStillMine() else { return }
                self.work?.isRefused = true
                reply(.skip)
                // The app may be waiting to end, and Sparkle's helper would then install it.
                try? await Task.sleep(for: .seconds(1))
                if isStillMine() { finish(error) }
                return
            }
            guard isStillMine() else { return }
            answer = reply
            finish(nil)
        }
    }
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) { hasBegun() }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func dismissUpdateInstallation() {
        // Sparkle has given up.
        if answer != nil { onLost() }
        answer = nil
        if work?.isRefused != true { finish(UpdateError.feed("Sparkle gave up.")) }
        hasBegun()
    }
}
