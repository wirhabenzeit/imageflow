import Observation
import SwiftUI

/// Observable state for the canvas overlay banner (reconnecting, post-crash notice, or stopped).
@MainActor @Observable
public final class ServiceBannerState {
    public enum Mode: Equatable, Sendable {
        case hidden
        /// A new service is starting, or the window is being rebuilt from it.
        case reconnecting(String)
        /// The window carries on again; these lines say what a crash cost.
        case notice([String], copy: String?)
        /// The window will not start another service: why, with Try Again and Close Book.
        case stopped(String, detail: [String], copy: String?)
    }

    public private(set) var mode: Mode = .hidden
    @ObservationIgnored public var onRetry: (() -> Void)?
    @ObservationIgnored public var onClose: (() -> Void)?
    @ObservationIgnored public var onCopy: ((String) -> Void)?

    public init() {}

    public var isHidden: Bool { mode == .hidden }

    public var message: String {
        switch mode {
        case .hidden: ""
        case .reconnecting(let text): text
        case .notice(let lines, _): lines.joined(separator: "\n")
        case .stopped(let reason, let detail, _): ([reason] + detail).joined(separator: "\n")
        }
    }

    public var showsSpinner: Bool {
        if case .reconnecting = mode { return true }
        return false
    }

    public var copyText: String? {
        switch mode {
        case .notice(_, let text), .stopped(_, _, let text): text
        default: nil
        }
    }

    public var showsRetry: Bool { if case .stopped = mode { return true }; return false }
    public var showsClose: Bool { if case .stopped = mode { return true }; return false }
    public var showsDismiss: Bool { if case .notice = mode { return true }; return false }

    /// The titles of the buttons currently showing, for checks.
    public var buttonTitles: [String] {
        var titles: [String] = []
        if copyText != nil { titles.append("Copy Text") }
        if showsRetry { titles.append("Try Again") }
        if showsClose { titles.append("Close Book") }
        if showsDismiss { titles.append("OK") }
        return titles
    }

    public func show(_ next: Mode) { mode = next }

    @discardableResult
    public func press(_ title: String) -> Bool {
        guard buttonTitles.contains(title) else { return false }
        switch title {
        case "Copy Text": if let copyText { onCopy?(copyText) }
        case "Try Again": onRetry?()
        case "Close Book": onClose?()
        case "OK": show(.hidden)
        default: return false
        }
        return true
    }
}

/// Cross-platform SwiftUI service status banner.
public struct ServiceBannerContentView: View {
    public let state: ServiceBannerState
    public init(state: ServiceBannerState) { self.state = state }

    public var body: some View {
        HStack(spacing: 10) {
            if state.showsSpinner {
                ProgressView()
                    .controlSize(.small)
            }
            Text(state.message)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("service.banner.text")

            if let copyText = state.copyText {
                Button("Copy Text") { state.onCopy?(copyText) }
                    .controlSize(.small)
                    .accessibilityIdentifier("service.banner.copy")
            }
            if state.showsRetry {
                Button("Try Again") { state.onRetry?() }
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("service.banner.retry")
            }
            if state.showsClose {
                Button("Close Book") { state.onClose?() }
                    .controlSize(.small)
                    .accessibilityIdentifier("service.banner.close")
            }
            if state.showsDismiss {
                Button("OK") { state.show(.hidden) }
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 10)
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .background(bannerBackground, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 1) }
        .accessibilityIdentifier("service.banner")
    }

    private var bannerBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor).opacity(0.96)
        #else
        Color(uiColor: .secondarySystemBackground).opacity(0.96)
        #endif
    }
}
