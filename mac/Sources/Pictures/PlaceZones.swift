import CoreLocation
import Foundation

/// The offset of a capture time that has none, from the place the picture was taken (API-020): a drone's, read through
/// Lightroom Classic. The rules of desktop/place-zones.ts: a zone is asked once per cell of about 10 km, a failed lookup
/// is not kept, and after one none is asked for five minutes.
actor PlaceZones {
    enum Answer: Sendable { case zone(TimeZone), none, unknown }
    typealias Lookup = @Sendable (_ latitude: Double, _ longitude: Double) async -> Answer

    private let lookup: Lookup
    private let pause: TimeInterval
    private var zones: [String: Answer] = [:]
    private var failed: Date?

    init(pause: TimeInterval = 300, lookup: @escaping Lookup) { self.lookup = lookup; self.pause = pause }

    func placed(_ facts: PictureFacts) async -> PictureFacts {
        guard let captured = facts.captured, captured.offset == nil, let latitude = facts.latitude, let longitude = facts.longitude, !Task.isCancelled else { return facts }
        let cell = String(format: "%.1f,%.1f", latitude, longitude)
        var answer = zones[cell]
        if answer == nil {
            if let failed, Date().timeIntervalSince(failed) < pause { return facts }
            answer = await lookup(latitude, longitude)
            if case .unknown? = answer { failed = Date() } else { zones[cell] = answer }
        }
        guard case .zone(let zone)? = answer, let offset = Self.offset(of: zone, atWallTime: captured.dateTime) else { return facts }
        var placed = facts
        placed.captured?.offset = offset
        return placed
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
        do { return try await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: latitude, longitude: longitude)).first?.timeZone.map(Answer.zone) ?? Answer.none }
        catch let error as CLError where error.code == .geocodeFoundNoResult { return .none }
        catch { return .unknown }
    }
}
