import CoreLocation
import Foundation
import Synchronization

/// The offset of a capture time that has none, from the place the picture was taken (API-020): a drone's, read through
/// Lightroom Classic. The rules of desktop/place-zones.ts: a zone is asked once per cell of about 10 km, a failed lookup
/// is not kept, and after one none is asked for five minutes. Unlike there, nothing waits for a lookup: `placed` uses what
/// is known, and `look` asks for the rest.
final class PlaceZones: Sendable {
    enum Answer: Sendable { case zone(TimeZone), none, unknown }
    typealias Lookup = @Sendable (_ latitude: Double, _ longitude: Double) async -> Answer

    private let lookup: Lookup
    private let pause: TimeInterval
    private let timeout: Duration
    private struct State {
        var zones: [String: Answer] = [:]
        var asking: [String: Task<Void, Never>] = [:]
        var failed: Date?
    }
    private let state = Mutex(State())

    init(pause: TimeInterval = 300, timeout: Duration = .seconds(15), lookup: @escaping Lookup) { self.lookup = lookup; self.pause = pause; self.timeout = timeout }

    /// The place of facts that lack an offset only a place can tell.
    private static func place(_ facts: PictureFacts) -> (cell: String, latitude: Double, longitude: Double)? {
        guard let captured = facts.captured, captured.offset == nil, let latitude = facts.latitude, let longitude = facts.longitude else { return nil }
        return (String(format: "%.1f,%.1f", latitude, longitude), latitude, longitude)
    }

    /// With the offset of its place where that is known. `isUnknown` where it has yet to be asked.
    func placed(_ facts: PictureFacts) -> (facts: PictureFacts, isUnknown: Bool) {
        guard let place = Self.place(facts) else { return (facts, false) }
        let known: Answer? = state.withLock { $0.zones[place.cell] }
        guard let answer = known else { return (facts, true) }
        guard case .zone(let zone) = answer, let offset = Self.offset(of: zone, atWallTime: facts.captured!.dateTime) else { return (facts, false) }
        var placed = facts
        placed.captured?.offset = offset
        return (placed, false)
    }

    /// Asks for the places of these, one after the other, and tells which of them have an offset now.
    func look(_ pictures: [(id: String, facts: PictureFacts)]) async -> Set<String> {
        for (_, facts) in pictures {
            guard let place = Self.place(facts) else { continue }
            await state.withLock { state -> Task<Void, Never>? in
                if let own = state.asking[place.cell] { return own }
                if state.zones[place.cell] != nil || state.failed.map({ Date().timeIntervalSince($0) < pause }) == true { return nil }
                let own = Task { await ask(place) }
                state.asking[place.cell] = own
                return own
            }?.value
        }
        return Set(pictures.filter { placed($0.facts).facts.captured?.offset != nil }.map(\.id))
    }

    private func ask(_ place: (cell: String, latitude: Double, longitude: Double)) async {
        let answer = (try? await withPictureDeadline(timeout) { [lookup] _ in await lookup(place.latitude, place.longitude) }) ?? .unknown
        state.withLock { state in
            state.asking[place.cell] = nil
            if case .unknown = answer { state.failed = Date() } else { state.zones[place.cell] = answer }
        }
    }

    /// At the instant the wall clock shows `dateTime`, so a time just after a change of summer time has the offset after it.
    static func offset(of zone: TimeZone, atWallTime dateTime: String) -> String? {
        guard let wall = ISO8601DateFormatter().date(from: dateTime + "Z") else { return nil }
        let first = zone.secondsFromGMT(for: wall)
        let minutes = zone.secondsFromGMT(for: wall.addingTimeInterval(-Double(first))) / 60
        return String(format: "%@%02d:%02d", minutes < 0 ? "-" : "+", abs(minutes) / 60, abs(minutes) % 60)
    }

    /// Apple's geocoder: it needs the network and no permission. No test runs it.
    static let geocoder: Lookup = { latitude, longitude in
        let request = await PlaceRequest()
        return await withTaskCancellationHandler { await request.answer(latitude, longitude) } onCancel: { Task { @MainActor in request.cancel() } }
    }
}

/// One request to Apple's geocoder, which answers on the main thread and is asked and cancelled there too.
@MainActor private final class PlaceRequest {
    private let geocoder = CLGeocoder()

    func answer(_ latitude: Double, _ longitude: Double) async -> PlaceZones.Answer {
        // Cancelled before it began: `cancel` may have come already.
        if Task.isCancelled { return .unknown }
        return await withCheckedContinuation { waiting in
            geocoder.reverseGeocodeLocation(CLLocation(latitude: latitude, longitude: longitude)) { @Sendable found, error in
                if let error { return waiting.resume(returning: (error as? CLError)?.code == .geocodeFoundNoResult ? .none : .unknown) }
                waiting.resume(returning: found?.first?.timeZone.map(PlaceZones.Answer.zone) ?? PlaceZones.Answer.none)
            }
        }
    }
    func cancel() { geocoder.cancelGeocode() }
}
