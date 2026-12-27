import Foundation
import ImageFlowBookCore
import ImageFlowUI

/// One release, as `update.json` has it (`NativeUpdateRelease` in src/update-feed.ts).
public struct UpdateRelease: Equatable, Sendable {
    public let version: String, url: URL, name: String, notes: String, published: String, sha256: String, size: Int, build: String, minimumSystemVersion: String, edSignature: String

    init(_ json: Any?) throws {
        guard let json = json as? [String: Any], let version = json["version"] as? String, UpdateChannel(ofVersion: version) != nil, let link = json["url"] as? String,
              let components = URLComponents(string: link), components.host?.isEmpty == false, Self.isSafe(components), let url = components.url,
              let name = json["name"] as? String, let notes = json["notes"] as? String, let published = json["pub_date"] as? String, Self.isDate(published),
              let sha256 = json["sha256"] as? String, sha256.wholeMatch(of: #/[a-f0-9]{64}/#) != nil, let size = Self.whole(json["size"]), size > 0,
              let build = json["build"] as? String, build.wholeMatch(of: #/[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}/#) != nil,
              let system = json["minimumSystemVersion"] as? String, system.wholeMatch(of: #/[0-9]{1,4}\.[0-9]{1,4}(\.[0-9]{1,4})?/#) != nil,
              let signature = json["edSignature"] as? String, signature.wholeMatch(of: #/[A-Za-z0-9+/]{85}[AQgw]==/#) != nil else { throw UpdateError.feed("Invalid update release.") }
        (self.version, self.url, self.name, self.notes, self.published, self.sha256, self.size, self.build, minimumSystemVersion, edSignature) =
            (version, url, name, notes, published, sha256, size, build, system, signature)
    }
    /// From a server on this Mac only for a check.
    private static func isSafe(_ link: URLComponents) -> Bool { link.scheme?.lowercased() == "https" || !CheckMode.isRelease && link.scheme == "http" && link.host == "127.0.0.1" }
    private static func isDate(_ text: String) -> Bool { (try? Date(text, strategy: .iso8601)) != nil || (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) != nil }
    /// JSON's `true` is a number for Foundation.
    static func whole(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let whole = Int(exactly: number.doubleValue), abs(whole) <= SemVer.largest else { return nil }
        return whole
    }
}

extension UpdateChannel {
    /// The channel that a release of this version is in by itself; nil for one that is never published.
    public init?(ofVersion version: String) {
        guard let version = SemVer(version), !version.hasBuild else { return nil }
        if version.prerelease.isEmpty { self = .stable } else if version.prerelease[0] == .text("beta") { self = .beta } else { return nil }
    }
}

public enum UpdateError: LocalizedError, Equatable {
    /// The feed cannot be reached or read. Trying again may help.
    case feed(String)
    /// What was found is not what the feed said, or is not signed as it has to be.
    case refused(String)
    public var errorDescription: String? { switch self { case .feed(let why), .refused(let why): why } }
}

/// The rules of `selectNativeUpdate` in src/update-feed.ts. Tests/UpdatesTests/Fixtures/update-feed.json holds both to the same answers.
public enum UpdateFeed {
    public static let platform = "darwin-arm64"

    public enum Choice: Equatable, Sendable {
        case current, update(UpdateRelease)
        /// There is a later version, and this Mac cannot run it.
        case needsSystem(version: String, minimum: String)
    }

    /// `json`: of RELEASES.json.
    public static func select(_ json: Any, channel: UpdateChannel, installed: String, system: String) throws -> Choice {
        guard let now = SemVer(installed), let feed = json as? [String: Any], UpdateRelease.whole(feed["schemaVersion"]) == 1, feed["channel"] as? String == channel.rawValue,
              feed["platform"] as? String == platform, let head = feed["release"] else { throw UpdateError.feed("Invalid update feed.") }
        if head is NSNull { return .current }
        let release = try UpdateRelease(head)
        guard let next = SemVer(release.version), channel == .beta || UpdateChannel(ofVersion: release.version) == .stable else { throw UpdateError.feed("The stable feed contains a prerelease.") }
        guard next > now else { return .current }
        return isAtLeast(system, release.minimumSystemVersion) ? .update(release) : .needsSystem(version: release.version, minimum: release.minimumSystemVersion)
    }

    public static func isAtLeast(_ system: String, _ minimum: String) -> Bool {
        func parts(_ text: String) -> [Int] { (text.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]).prefix(3).map { $0 } }
        return !parts(system).lexicographicallyPrecedes(parts(minimum))
    }

    public static func feed(_ base: URL, _ channel: UpdateChannel) -> URL { base.appendingPathComponent("\(channel.rawValue)/\(platform)/RELEASES.json") }
    public static func release(_ base: URL, _ version: String) -> URL { base.appendingPathComponent("releases/\(version)/\(platform)/update.json") }
    /// The same release in the one form that Sparkle takes.
    public static func appcast(_ base: URL, _ version: String) -> URL { base.appendingPathComponent("releases/\(version)/\(platform)/appcast.xml") }
}
