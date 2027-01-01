import CoreLocation
import Foundation
import ImageFlowConcurrency

/// The time zones of places, for capture times that have no offset (API-020): of a drone's picture read through Lightroom Classic, and of a photo in Apple Photos whose original is not on this Mac or
/// records none. A zone is asked once per cell of about 10 km, so a trip's photos ask a handful of times, and all who want the same one wait for the same question. A failed lookup is not kept.
public actor PlaceZones {
    public enum Answer: Equatable, Sendable {
        case zone(TimeZone)
        /// It has none, as the open sea.
        case none
        /// It could not be looked up now: offline, asked too often, not in time, or given up.
        case unknown
    }
    typealias Lookup = @Sendable (_ latitude: Double, _ longitude: Double) async -> Answer

    /// With Apple's geocoder, for all that the app shows.
    public static let shared = PlaceZones(lookup: geocoder)

    private struct Question { let task: Task<Answer, Never>; var waiting = 0 }
    private let lookup: Lookup
    private let pause: TimeInterval
    private let timeout: Duration
    private var zones: [String: Answer] = [:]
    private var asking: [String: Question] = [:]
    private var failed: Date?

    /// `pause`: for so long after a failure `look` asks nothing.
    init(pause: TimeInterval = 300, timeout: Duration = .seconds(15), lookup: @escaping Lookup) { self.lookup = lookup; self.pause = pause; self.timeout = timeout }

    private static func cell(_ latitude: Double, _ longitude: Double) -> String { String(format: "%.1f,%.1f", latitude, longitude) }

    /// The zone at a place, asked for unless it is known. `unknown` at once when the task is cancelled, and the question is given up when nobody waits for it any more.
    public func zone(latitude: Double, longitude: Double) async -> Answer {
        let cell = Self.cell(latitude, longitude)
        if let known = zones[cell] { return known }
        let task = asking[cell]?.task ?? Task { await ask(cell, latitude, longitude) }
        asking[cell, default: Question(task: task)].waiting += 1
        let answer = try? await FirstAnswer<Answer>().run { await task.value }
        // It may have been answered, and another one asked since.
        if asking[cell]?.task == task {
            asking[cell]?.waiting -= 1
            if asking[cell]?.waiting == 0 {
                task.cancel()
                asking[cell] = nil
            }
        }
        return answer ?? .unknown
    }
    private func ask(_ cell: String, _ latitude: Double, _ longitude: Double) async -> Answer {
        let answer = (try? await withPictureDeadline(timeout) { [lookup] _ in await lookup(latitude, longitude) }) ?? .unknown
        // Given up: whoever asks by now has a question of their own.
        guard !Task.isCancelled else { return .unknown }
        asking[cell] = nil
        if answer != .unknown { zones[cell] = answer }
        return answer
    }

    /// How many wait for the zone of a place.
    func waiting(latitude: Double, longitude: Double) -> Int { asking[Self.cell(latitude, longitude)]?.waiting ?? 0 }

    // MARK: Facts that lack an offset

    /// The place of facts that lack an offset only a place can tell.
    private static func place(_ facts: PictureFacts) -> (latitude: Double, longitude: Double)? {
        guard let captured = facts.captured, captured.offset == nil, let latitude = facts.latitude, let longitude = facts.longitude else { return nil }
        return (latitude, longitude)
    }

    /// With the offset of its place where that is known. `isUnknown` where it has yet to be asked: this waits for no lookup.
    func placed(_ facts: PictureFacts) -> (facts: PictureFacts, isUnknown: Bool) {
        guard let place = Self.place(facts) else { return (facts, false) }
        guard let answer = zones[Self.cell(place.latitude, place.longitude)] else { return (facts, true) }
        guard case .zone(let zone) = answer, let offset = Self.offset(of: zone, atWallTime: facts.captured!.dateTime) else { return (facts, false) }
        var placed = facts
        placed.captured?.offset = offset
        return (placed, false)
    }

    /// Asks for the places of these, one after the other, and tells which of them have an offset now. After a failure it asks for none for five minutes.
    func look(_ pictures: [(id: String, facts: PictureFacts)]) async -> Set<String> {
        for (_, facts) in pictures {
            guard let place = Self.place(facts), zones[Self.cell(place.latitude, place.longitude)] == nil, !Task.isCancelled else { continue }
            if asking[Self.cell(place.latitude, place.longitude)] == nil, let failed, Date().timeIntervalSince(failed) < pause { continue }
            if await zone(latitude: place.latitude, longitude: place.longitude) == .unknown, !Task.isCancelled { failed = Date() }
        }
        return Set(pictures.filter { placed($0.facts).facts.captured?.offset != nil }.map(\.id))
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
