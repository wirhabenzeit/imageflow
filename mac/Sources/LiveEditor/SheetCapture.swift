import CoreGraphics
import Foundation
import ImageFlowConcurrency
import ImageFlowOpenBook
import ImageFlowPageChannel

/// The picture of a sheet as it leaves the editor, so that the canvas shows what was saved without drawing it again.
///
/// The page says when it shows that revision of the sheet and where, and hides what its editors draw over it; the engine takes the picture; then the page shows everything again and says whether the
/// sheet stayed as it was (mac/web/sheet/capture.ts). Each of the three has its own limit, and none outlives the page or the task that asks: a picture that comes later than that is nobody's. The
/// page is told in every case that it can go on, and does so by itself when it does not hear of it.
@MainActor
public struct SheetCapture {
    /// How long the page may take to get ready, the engine for the picture, and the page to say whether it is a good one. Together they stay within the page's own limit (`captureLimits`).
    public struct Limits: Sendable {
        public var ready: Duration, picture: Duration, end: Duration
        public init(ready: Duration = .seconds(9.5), picture: Duration = .seconds(5), end: Duration = .seconds(2)) { (self.ready, self.picture, self.end) = (ready, picture, end) }
    }
    public enum Problem: Error, LocalizedError, Equatable {
        case noView, outdated, slow
        public var errorDescription: String? {
            switch self {
            case .noView: "The editor shows no sheet."
            case .outdated: "The sheet changed while its picture was taken."
            case .slow: "The picture of the sheet was not taken in time."
            }
        }
    }

    private let page: LivePage, limits: Limits
    public init(of page: LivePage, limits: Limits = Limits()) { (self.page, self.limits) = (page, limits) }

    /// `revision`: the one that the sheet was finished with; nil takes what is shown.
    public func take(_ spread: String, _ revision: String?) async throws -> SheetPreview {
        guard let view = page.view else { throw Problem.noView }
        let id = UUID().uuidString
        do {
            let place = try await ask(PageAsksPrepareCapture(capture: id, spread: spread, revision: revision), within: limits.ready)
            let png = try await picture(view, CGRect(x: place.x, y: place.y, width: place.width, height: place.height))
            let end = try await ask(PageAsksEndCapture(capture: id), within: limits.end, mustGo: true)
            guard end.valid else { throw Problem.outdated }
            return SheetPreview(png: png, pictures: SheetPreview.Pictures(rawValue: place.pictures) ?? .drawing)
        } catch {
            // It may have hidden its editors, also if it did not say so in time. A second one of these does nothing.
            page.channel.send(PageAsksEndCapture(capture: id), timeout: limits.end, mustGo: true) { _ in }
            throw error
        }
    }

    private func ask<Question: PageAsk>(_ question: Question, within time: Duration, mustGo: Bool = false) async throws -> Question.Reply {
        let call = FirstAnswer<Question.Reply>()
        return try await page.whileHere(call) { page.channel.send(question, timeout: time, mustGo: mustGo) { result in call.end(result.mapError { $0 }) } }
    }
    private func picture(_ view: any EditorPageView, _ rect: CGRect) async throws -> Data {
        let call = FirstAnswer<Data>()
        let work = Task { do { call.end(.success(try await view.picture(of: rect))) } catch { call.end(.failure(error)) } }
        let limit = Task { [limits] in
            try await Task.sleep(for: limits.picture)
            call.end(.failure(Problem.slow))
        }
        defer {
            limit.cancel()
            work.cancel()
        }
        return try await page.whileHere(call) {}
    }
}
