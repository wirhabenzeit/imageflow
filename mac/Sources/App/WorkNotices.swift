import AppKit
import ImageFlowAppSupport
import ImageFlowSettings
import ImageFlowSyncSchedule
import UserNotifications

/// Notifications of macOS for long work that ends while the user is in another app, if they want any (Settings → General). When there is one is `WorkNoticeRule`'s; what work there is, whoever does it says.
@MainActor
final class WorkNotices {
    private let settings: NativeSettings, ports: AppPorts
    private var rule = WorkNoticeRule()
    /// What a click on a notification shows, besides the app.
    private var shows: [String: () -> Void] = [:]
    /// Books sync one after the other: a sync has ended when none has begun for so long.
    private var settling: Task<Void, Never>?
    // For tests, which do not wait, and run behind other apps.
    var now: () -> Date = Date.init, isInFront: () -> Bool = { NSApp.isActive }, settles = Duration.seconds(5)

    init(_ settings: NativeSettings, _ ports: AppPorts) { (self.settings, self.ports) = (settings, ports) }

    /// Before the app has started: a click may have started it.
    func start() { ports.watchNotices { [weak self] id in self?.shows[id]?() } }
    /// What was said is seen in the app now.
    func cameToFront() {
        rule.cameToFront()
        if settings.notifiesOfLongWork { ports.takeDownNotices() }
    }

    /// Also while the user wants none: they may turn it on meanwhile. `show` is called for a click.
    func began(_ id: String, show: (() -> Void)? = nil) {
        rule.began(id, .job, at: now())
        shows[id] = show
    }
    /// A notification can be clicked after the export ends, but there is no window to show after it closes.
    func windowClosed(_ id: String) {
        shows[id] = nil
        ended(id, nil)
    }
    /// It goes on once the user has answered.
    func waits(_ id: String, _ notice: WorkNotice) { if rule.waits(id, notice, at: now(), isInFront: isInFront()) { say(notice, of: id) } }
    /// `notice` nil: the user has ended it.
    func ended(_ id: String, _ notice: WorkNotice?) { if rule.ended(id, notice, at: now(), isInFront: isInFront()) { say(notice, of: id) } }
    private func say(_ notice: WorkNotice?, of id: String) { if let notice, settings.notifiesOfLongWork { ports.notify(id, notice) } }

    // MARK: Sync

    private static let sync = "sync"
    func look(at sync: AppSync) { syncs(sync.isWorking) { [weak sync] in sync.map { ($0.overview.summary, $0.templates.status.problem != nil) } } }
    /// `standing`: how it stands when it has ended, of the books and whether the templates have a problem.
    func syncs(_ isWorking: Bool, _ standing: @escaping () -> (SyncOverview.Summary, templatesFailed: Bool)?) {
        if isWorking {
            settling?.cancel()
            settling = nil
            return rule.began(Self.sync, .sync, at: now())
        }
        guard rule.isRunning(Self.sync), settling == nil else { return }
        let stopped = now()
        settling = Task { [weak self, settles] in
            try? await Task.sleep(for: settles)
            guard let self, !Task.isCancelled else { return }
            settling = nil
            let notice = standing().flatMap { Self.notice(of: $0.0, templatesFailed: $0.templatesFailed) }
            if rule.ended(Self.sync, notice, at: stopped, isInFront: isInFront()) { say(notice, of: Self.sync) }
        }
    }
    /// nil: it goes on by itself when there is a network again, or the user has turned it off.
    static func notice(of summary: SyncOverview.Summary, templatesFailed: Bool) -> WorkNotice? {
        switch summary {
        case .needsUser(let books): .syncWaits(books: books)
        case .failing: .syncFailed
        case .idle: templatesFailed ? .syncFailed : .synced
        case .unavailable, .waitingForNetwork, .syncing: nil
        }
    }
}

/// The notifications of this app at macOS. Nothing here asks the user but `isAllowed(asks: true)`.
final class NoticeCentre: NSObject, UNUserNotificationCenterDelegate {
    @MainActor static let shared = NoticeCentre()
    @MainActor private var opened: (String) -> Void = { _ in }

    @MainActor func watch(_ opened: @escaping (String) -> Void) {
        self.opened = opened
        UNUserNotificationCenter.current().delegate = self
    }
    nonisolated static func isAllowed(asks: Bool) async -> Bool {
        let centre = UNUserNotificationCenter.current()
        switch await centre.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return true
        case .notDetermined where asks: return (try? await centre.requestAuthorization(options: [.alert])) == true
        default: return false
        }
    }
    /// One of the same ID takes the place of the one before. Without permission macOS drops it.
    nonisolated static func post(_ id: String, _ notice: WorkNotice) async {
        let content = UNMutableNotificationContent()
        (content.title, content.body) = (notice.title, notice.body)
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
    static func takeDown() { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }

    // While the app is in front macOS shows none, as there is no `willPresent` here.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        await MainActor.run { NoticeCentre.shared.opened(id) }
    }
}
