import Foundation

/// A version as semver.org has it, in its one spelling: no `v`, no spaces. The order is that of the `semver` package, by which the Electron app compares.
public struct SemVer: Comparable, Sendable {
    public let major: Int, minor: Int, patch: Int, prerelease: [Identifier], hasBuild: Bool

    public enum Identifier: Comparable, Sendable {
        case number(Int), text(String)
        public static func < (a: Identifier, b: Identifier) -> Bool {
            switch (a, b) {
            case (.number(let a), .number(let b)): a < b
            case (.text(let a), .text(let b)): a.utf8.lexicographicallyPrecedes(b.utf8)
            // Numbers come first.
            case (.number, .text): true
            case (.text, .number): false
            }
        }
    }

    public init?(_ text: String) {
        guard text.utf8.count <= 256, text.utf8.allSatisfy({ $0 < 128 }), let match = text.wholeMatch(of: #/(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([0-9A-Za-z.-]+))?(?:\+([0-9A-Za-z.-]+))?/#),
              let major = Self.number(match.1), let minor = Self.number(match.2), let patch = Self.number(match.3) else { return nil }
        var identifiers: [Identifier] = []
        for part in match.4?.split(separator: ".", omittingEmptySubsequences: false) ?? [] {
            let isNumber = part.utf8.allSatisfy { (48...57).contains($0) }
            guard !part.isEmpty, !(isNumber && part.count > 1 && part.first == "0") else { return nil }
            // One that is too long for a number stays a text there, too.
            identifiers.append(isNumber ? Self.number(part).flatMap { $0 < Self.largest ? .number($0) : nil } ?? .text(String(part)) : .text(String(part)))
        }
        if let build = match.5, build.split(separator: ".", omittingEmptySubsequences: false).contains(where: \.isEmpty) { return nil }
        (self.major, self.minor, self.patch, prerelease, hasBuild) = (major, minor, patch, identifiers, match.5 != nil)
    }
    /// JavaScript's largest whole number.
    static let largest = 9_007_199_254_740_991
    private static func number(_ text: Substring) -> Int? { Int(text).flatMap { $0 <= largest ? $0 : nil } }

    public static func == (a: SemVer, b: SemVer) -> Bool { !(a < b) && !(b < a) }
    public static func < (a: SemVer, b: SemVer) -> Bool {
        let (left, right) = ([a.major, a.minor, a.patch], [b.major, b.minor, b.patch])
        guard left == right else { return left.lexicographicallyPrecedes(right) }
        // A final version comes after its prereleases.
        guard !a.prerelease.isEmpty, !b.prerelease.isEmpty else { return !a.prerelease.isEmpty && b.prerelease.isEmpty }
        return a.prerelease.lexicographicallyPrecedes(b.prerelease)
    }

    /// CFBundleVersion of a release with this version (`buildNumber` in mac/identity.mjs), by which Sparkle compares.
    public var buildNumber: String? {
        guard !hasBuild else { return nil }
        var last = prerelease.isEmpty ? 999 : 0
        if prerelease.count == 2, prerelease[0] == .text("beta"), case .number(let number) = prerelease[1] {
            guard number < 999 else { return nil }
            last = number
        }
        let (scaled, isTooLarge) = patch.multipliedReportingOverflow(by: 1000)
        return isTooLarge ? nil : "\(major).\(minor).\(scaled + last)"
    }
}
