import SwiftUI

/// What is asked in, and the answer of, the template network-trust sheet (ADR 0006), shared between macOS and iPadOS.
@MainActor
public final class BookTrustState {
    public static let message = "Trust this book’s template?"
    public static let trustButton = "Trust This Book"
    public static let declineButton = "Not Now"
    public static let intro = "Its template contains code that loads maps or data from:"
    public static let caution = "Trust only books you made or got from someone you trust. A trusted book does not ask again, even when its template changes."

    public let origins: [String]
    public var onAnswer: ((Bool) -> Void)?

    public init(origins: [String]) {
        self.origins = origins
    }

    public func trust() { onAnswer?(true) }
    public func decline() { onAnswer?(false) }
}

/// Cross-platform sheet asking whether to trust a book's template to reach its declared external sites.
/// "Not Now" is the default action so an accidental Return never trusts an untrusted book.
public struct BookTrustSheetView: View {
    public let state: BookTrustState

    public init(state: BookTrustState) {
        self.state = state
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "network.badge.shield.half.filled")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 8) {
                    Text(BookTrustState.message)
                        .font(.headline)

                    Text(BookTrustState.intro)
                        .font(.subheadline)
                        .foregroundStyle(.primary)

                    if !state.origins.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(state.origins, id: \.self) { origin in
                                Text(origin)
                                    .font(.system(.callout, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.insetGround, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    Text(BookTrustState.caution)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            HStack {
                Spacer()
                Button(BookTrustState.trustButton) {
                    state.trust()
                }
                .buttonStyle(.bordered)

                // A Return meant for the book must never trust it.
                Button(BookTrustState.declineButton) {
                    state.decline()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .modifier(TrustExitCommandModifier { state.decline() })
    }
}

private struct TrustExitCommandModifier: ViewModifier {
    let action: () -> Void

    func body(content: Content) -> some View {
        #if os(macOS)
        content.onExitCommand(perform: action)
        #else
        content
        #endif
    }
}
