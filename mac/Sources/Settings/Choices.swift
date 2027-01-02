import Foundation

/// How the app looks. Pages and PDFs keep the template's colours.
public enum AppAppearance: String, CaseIterable, Sendable {
    case light, dark, system
    public var title: String { rawValue.capitalized }
}

/// Which releases the user gets.
public enum UpdateChannel: String, CaseIterable, Sendable {
    case stable, beta
    public var title: String { rawValue.capitalized }
}
