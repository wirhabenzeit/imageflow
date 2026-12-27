import SwiftUI

/// Says that an update is ready (src/UpdateNotice.tsx), over a corner of a window, until the user restarts the app or answers Later: then in no window any more.
public struct UpdateNoticeView: View {
    private let state: UpdatesState
    public init(state: UpdatesState) { self.state = state }

    public var body: some View {
        if state.hasNotice {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
                Text("An ImageFlow update is ready.").fixedSize()
                Button("Later") { withAnimation(.easeIn(duration: 0.15)) { state.isDismissed = true } }
                Button(UpdatesState.Command.restart.rawValue) { state.onCommand?(.restart) }.buttonStyle(.borderedProminent)
            }
            .font(.callout)
            .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 10)
            .background(.regularMaterial, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
            .padding(12)
            .transition(.opacity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("ImageFlow update")
            .accessibilityIdentifier("update.notice")
        }
    }
}
