import Foundation
import ImageFlowPictures

/// The app’s Photos library (`PhotosLibraryPort`) as the pictures module reads one.
final class PhotosLibrarySource: PhotosSource {
    private let library: PhotosLibraryPort
    init(_ library: PhotosLibraryPort) { self.library = library }

    var status: String { library.status }
    func requestAccess() async -> String { await library.requestAccess() }
    func cloudIdentifiers(_ locals: [String]) async throws -> [String?] { try await told { try await library.cloudIdentifiers(locals) } }
    func localIdentifiers(_ clouds: [String]) async throws -> [String?] { try await told { try await library.localIdentifiers(clouds) } }
    func rows(_ locals: [String]) async throws -> [PhotosRow?] {
        try await told { try await library.facts(locals) }.map { $0.map { fact in
            PhotosRow(width: fact.width, height: fact.height, created: fact.created, latitude: fact.latitude, longitude: fact.longitude, offsetMinutes: fact.offsetMinutes,
                      offsetGuessed: fact.offsetGuessed, adjusted: fact.adjusted, base: fact.base, caption: fact.caption, keywords: fact.keywords,
                      filename: fact.filename, type: fact.type, favorite: fact.favorite)
        } }
    }
    func image(local: String, file: URL, full: Bool, progress: @escaping @Sendable () -> Void) async throws {
        _ = try await told { try await library.image(local: local, file: file.path, full: full, progress: { _ in progress() }) }
    }
    func track(_ locals: [String]) { library.track(locals) }
    func subscribe(_ listener: @escaping @Sendable (PhotosSourceChange) -> Void) -> PictureWatch {
        let subscription = library.subscribe { event in
            switch event {
            case .status: listener(.status)
            case .changed(let locals): listener(.changed(locals))
            }
        }
        return PictureWatch { subscription.cancel() }
    }

    private func told<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() }
        catch let failure as ServiceFailure { throw PhotosSourceFailure(message: failure.message, code: failure.code, underlying: failure.underlying) }
    }
}
