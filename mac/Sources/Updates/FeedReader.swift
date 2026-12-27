import Foundation
import ImageFlowBookCore
import ImageFlowUI

/// Reads the feed below one address, and says which release to install (`checkUpdateFeed` in desktop/update-feed.ts).
public struct FeedReader: Sendable {
    public let base: URL
    private let installed: String, system: String
    public init(base: URL, installed: String, system: String = FeedReader.system) { (self.base, self.installed, self.system) = (base, installed, system) }

    public static var system: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    /// The real feed is only for the app that users have: no check, test or development build asks it for anything.
    public static func mayRequest(_ url: URL, isUsersApp: Bool = CheckMode.isRelease && !CheckMode.isAsked) -> Bool {
        let host = url.host()?.lowercased() ?? "", isReal = ["imageflow.uk", "wirhabenzeit.github.io"].contains { host == $0 || host.hasSuffix("." + $0) }
        return isReal ? isUsersApp && url.scheme == "https" : url.scheme == "https" || !isUsersApp && host == "127.0.0.1"
    }

    public func choose(_ channel: UpdateChannel) async throws -> UpdateFeed.Choice {
        let choice = try UpdateFeed.select(try await Self.json(UpdateFeed.feed(base, channel)), channel: channel, installed: installed, system: system)
        guard case .update(let release) = choice else { return choice }
        guard try UpdateRelease(try await Self.json(UpdateFeed.release(base, release.version))) == release else { throw UpdateError.feed("Update release metadata changed during the check.") }
        return choice
    }

    public static let limit = 64 * 1024
    static func json(_ url: URL, timeout: TimeInterval = 15) async throws -> Any {
        guard mayRequest(url) else { throw UpdateError.feed("Only a release build that is no check may ask \(url.host() ?? "this address").") }
        let configuration = URLSessionConfiguration.ephemeral
        // Of the whole answer, not of each pause in it.
        (configuration.timeoutIntervalForResource, configuration.timeoutIntervalForRequest) = (timeout, timeout)
        (configuration.requestCachePolicy, configuration.urlCache, configuration.httpCookieStorage) = (.reloadIgnoringLocalAndRemoteCacheData, nil, nil)
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw UpdateError.feed("Update feed returned HTTP \(status)") }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit { throw UpdateError.feed("Update metadata exceeds 64 KiB.") }
        }
        return try JSONSerialization.jsonObject(with: data)
    }
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
