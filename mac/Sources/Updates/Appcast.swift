import Foundation
import ImageFlowBookCore
import ImageFlowUI

/// Where the signed appcast of a channel is. Sparkle reads it and chooses from it; scripts/generate-update-feeds.mjs publishes it (docs/development/native-release.md, Updates).
public enum Appcast {
    public static func address(_ base: URL, _ channel: UpdateChannel) -> URL { base.appendingPathComponent("\(channel.rawValue)/darwin-arm64/appcast.xml") }
    /// What Sparkle may take besides the releases of no channel, which are the final ones. By this a beta is not offered on stable, even if it got into that file.
    public static func allowed(_ channel: UpdateChannel) -> Set<String> { channel == .beta ? [UpdateChannel.beta.rawValue] : [] }

    /// The real feed is only for the app that users have: no check, test or development build asks it for anything.
    public static func mayRequest(_ url: URL, isUsersApp: Bool = CheckMode.isRelease && !CheckMode.isAsked) -> Bool {
        let host = url.host()?.lowercased() ?? "", isReal = ["imageflow.uk", "wirhabenzeit.github.io"].contains { host == $0 || host.hasSuffix("." + $0) }
        return isReal ? isUsersApp && url.scheme == "https" : url.scheme == "https" || !isUsersApp && host == "127.0.0.1"
    }
}

extension UpdateChannel {
    /// The channel that a release of this version is in by itself; nil for one that is never published (`channelOf` in mac/appcast.mjs).
    public init?(ofVersion version: String) {
        guard let match = version.wholeMatch(of: #/[0-9]+\.[0-9]+\.[0-9]+(-beta\.[0-9]+)?/#) else { return nil }
        self = match.1 == nil ? .stable : .beta
    }
}

public enum UpdateError: LocalizedError, Equatable {
    /// The feed or the download cannot be reached or read. Trying again may help.
    case feed(String)
    /// What was found is not signed as it has to be, or is not the app that the feed says.
    case refused(String)
    /// There is a later release, and this Mac or this copy of the app is not to have it: what Settings says of that.
    case withheld(String)
    public var errorDescription: String? { switch self { case .feed(let why), .refused(let why), .withheld(let why): why } }
}
