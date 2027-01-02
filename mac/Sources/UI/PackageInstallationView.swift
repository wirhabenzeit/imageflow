import SwiftUI

/// What is asked before the packages of a template can be bundled: the app does not install them, so it says what to run, and where (docs/decisions/0006-template-capabilities.md).
@MainActor
public final class PackageInstallationState {
    public enum Answer: Equatable, Sendable { case rebuild, choose, cancel }
    public static let message = "Install the template’s packages, then rebuild"
    public static let intro = "ImageFlow bundles npm packages into the template, but does not install them. Run this command in Terminal. It needs Node.js, and it installs outside the book:"
    public static let hint = "When it is done, choose Rebuild. If you have installed the packages in a folder of your own, such as a checkout of the template, choose that folder instead."
    public static let missing = "The packages are not there yet. Wait until the command is done, or look in Terminal for what went wrong."

    public let command: String
    /// The user has said before that they are installed.
    public let isAskedAgain: Bool
    public var onAnswer: ((Answer) -> Void)?
    private let copies: (String) -> Void

    /// `copies` puts a text on the clipboard.
    public init(command: String, isAskedAgain: Bool = false, copies: @escaping (String) -> Void) { (self.command, self.isAskedAgain, self.copies) = (command, isAskedAgain, copies) }

    public func copy() { copies(command) }
    public func answer(_ answer: Answer) { onAnswer?(answer) }
}

public struct PackageInstallationView: View {
    public let state: PackageInstallationState
    public init(state: PackageInstallationState) { self.state = state }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text(PackageInstallationState.message).font(.headline)
                    if state.isAskedAgain { Label(PackageInstallationState.missing, systemImage: "exclamationmark.triangle").font(.subheadline) }
                    Text(PackageInstallationState.intro).font(.subheadline)
                    Text(state.command)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.insetGround, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button("Copy Command") { state.copy() }
                    Text(PackageInstallationState.hint).font(.footnote).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("Choose Folder…") { state.answer(.choose) }
                Spacer()
                Button("Cancel") { state.answer(.cancel) }.keyboardShortcut(.cancelAction)
                Button("Rebuild") { state.answer(.rebuild) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 540)
    }
}
