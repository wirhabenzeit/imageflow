import Foundation
import Observation

/// Which releases the user gets (`UpdateChannel` in src/update-feed.ts).
public enum UpdateChannel: String, CaseIterable, Sendable {
    case stable, beta
    public var title: String { rawValue.capitalized }
}

/// Updates of the app, for Settings, the app menu and the notice (`UpdateState` of the Electron app). The Mac app moves it (mac/Sources/Updates/AppUpdater.swift).
@MainActor @Observable
public final class UpdatesState {
    public enum Phase: Equatable, Sendable {
        /// Whether this copy can be updated is not known yet.
        case initializing
        /// Nothing is looked for yet, and why.
        case held(String)
        case idle, checking
        /// How much of it there is; nil while that is not known, and while it is verified.
        case downloading(Double?)
        case ready(version: String)
        /// `later`: about a version that this Mac or this copy of the app does not get, and why.
        case current(later: String?)
        case failed(String), unavailable(String)
    }
    public enum Command: String, CaseIterable, Sendable { case check = "Check Now", restart = "Restart to Update" }

    public var phase: Phase = .initializing
    /// The notice was answered with Later.
    public var isDismissed = false
    public var isAutomatic = true
    public var channel: UpdateChannel = .stable
    @ObservationIgnored public var onCommand: ((Command) -> Void)?
    @ObservationIgnored public var onSetAutomatic: ((Bool) -> Void)?
    @ObservationIgnored public var onSetChannel: ((UpdateChannel) -> Void)?

    public init() {}

    public var isReady: Bool { if case .ready = phase { true } else { false } }
    public var canUpdate: Bool { switch phase { case .initializing, .unavailable: false; default: true } }
    public var canCheck: Bool { switch phase { case .idle, .current, .failed: true; default: false } }
    public var hasNotice: Bool { isReady && !isDismissed }
    /// What Settings says; nil for nothing.
    public var text: String? {
        switch phase {
        case .initializing: "Preparing update checks…"
        case .idle: nil
        case .checking: "Checking for updates…"
        case .downloading: "Downloading update…"
        case .ready(let version): "ImageFlow \(version) is ready to install."
        case .current(let later): later ?? "You’re up to date."
        case .held(let why), .failed(let why), .unavailable(let why): why
        }
    }
    public var isProblem: Bool { if case .failed = phase { true } else { false } }
    /// What can be pressed now.
    public var commands: [Command] { isReady ? [.restart] : canCheck ? [.check] : [] }
    @discardableResult public func press(_ title: String) -> Bool {
        guard let command = commands.first(where: { $0.rawValue == title }) else { return false }
        onCommand?(command)
        return true
    }
}
