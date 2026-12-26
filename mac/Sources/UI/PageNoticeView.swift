import Observation
import SwiftUI

/// What the editor page has to tell the user, over the canvas for a moment. An error stays until it is closed or something else is told.
@MainActor @Observable
public final class PageNoticeState {
    public struct Notice: Equatable, Sendable {
        public let text: String, isError: Bool
        public init(_ text: String, isError: Bool = false) { (self.text, self.isError) = (text, isError) }
    }
    public private(set) var notice: Notice?
    /// Told of each one, for VoiceOver.
    @ObservationIgnored public var onShow: ((Notice) -> Void)?
    /// How long a notice stays that is no error, as in the Electron app.
    @ObservationIgnored private let time: Duration
    @ObservationIgnored private var end: Task<Void, Never>?

    public init(time: Duration = .milliseconds(4500)) { self.time = time }

    public func show(_ next: Notice) {
        end?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { notice = next }
        onShow?(next)
        guard !next.isError else { return }
        end = Task { [weak self, time] in
            try? await Task.sleep(for: time)
            if !Task.isCancelled { self?.close() }
        }
    }
    public func close() {
        end?.cancel()
        withAnimation(.easeIn(duration: 0.15)) { notice = nil }
    }
}

public struct PageNoticeView: View {
    private let state: PageNoticeState
    public init(state: PageNoticeState) { self.state = state }

    public var body: some View {
        if let notice = state.notice {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if notice.isError { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).accessibilityLabel("Error") }
                Text(notice.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if notice.isError {
                    Button { state.close() } label: { Image(systemName: "xmark").imageScale(.small) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss").accessibilityLabel("Dismiss")
                }
            }
            .font(.callout)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(.regularMaterial, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
            .padding(12)
            .frame(maxWidth: 520)
            .transition(.opacity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("page.notice")
        }
    }
}
