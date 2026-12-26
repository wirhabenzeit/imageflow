import CryptoKit
import Foundation
@testable import ImageFlowPictures

/// ImageFlow.lrplugin's end of the bridge, as tests/lightroom-fake.ts plays it: it reads the bridge file, says hello,
/// polls for jobs and answers them from a catalog in memory, over real HTTP on this Mac. Lightroom is not touched.
actor FakeLightroomPlugin {
    struct Photo {
        var edits = 1, width = 6000, height = 4000, develop = 0
        var color = (0.5, 0.5, 0.5)
        var title: String?, rating: Int?
        var captured = "2026-06-01T09:30:00+02:00", gps: (Double, Double)?
    }
    struct Answer { var status: Int; var body: PictureJSON }

    static let catalog = "C0FFEE00-0000-4000-8000-000000000001"
    static func uuid(_ n: Int) -> String { "6A0D2D52-0D4E-4B1E-9B9B-" + String(format: "%012d", n) }

    let file: URL
    let version: String
    var photos: [String: Photo] = [:]
    var watched: [String] = []
    private(set) var jobs: [PictureJSON] = []
    /// How many polls were answered.
    private(set) var polls = 0
    /// Photos being edited in Develop: no thumbnail.
    var refused: Set<String> = []
    var keptColor: [String: (Double, Double, Double)] = [:]
    /// Writes renders here instead of the folder ImageFlow named.
    var outside: URL?
    /// These get a rating while they are rendered, once.
    var ratedMeanwhile: Set<String> = []
    /// Jobs of these types are never answered.
    var ignored: Set<String> = []
    var selection: [String] = []
    private var session = ""
    private var bridge: (port: Int, token: String) = (0, "")
    private var polling: Task<Void, Never>?

    init(file: URL, version: String = "1.3.1") { self.file = file; self.version = version }

    func update(_ change: @Sendable (isolated FakeLightroomPlugin) -> Void) { change(self) }
    func types() -> [String] { jobs.compactMap { $0["type"]?.string } }

    func readBridge() throws {
        let json = try PictureJSON(parsing: Data(contentsOf: file))
        bridge = (json["port"]!.integer!, json["token"]!.string!)
    }

    func call(_ method: String, _ path: String, _ body: PictureJSON? = nil, token: String? = nil, host: String? = nil) async throws -> Answer {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(bridge.port)\(path)")!)
        request.httpMethod = method
        request.setValue("Bearer " + (token ?? bridge.token), forHTTPHeaderField: "Authorization")
        if let host { request.setValue(host, forHTTPHeaderField: "Host") }
        request.httpBody = try body?.data()
        let (data, response) = try await URLSession.shared.data(for: request)
        return Answer(status: (response as! HTTPURLResponse).statusCode, body: try PictureJSON(parsing: data))
    }

    @discardableResult
    func connect(catalog: String = catalog) async throws -> Answer {
        try readBridge()
        let hello = try await call("POST", "/lightroom/hello", .object(["catalog": .object(["id": .string(catalog), "name": .string("Photos.lrcat")]), "plugin": .object(["version": .string(version)]), "lightroom": .string("15.0")]))
        session = hello.body["session"]?.string ?? ""
        watched = (hello.body["watch"]?.array ?? []).compactMap(\.string)
        polling?.cancel()
        polling = Task { await poll() }
        return hello
    }

    func quit(saying bye: Bool = true) async {
        polling?.cancel()
        if bye { _ = try? await post("bye", [:]) }
        await polling?.value
    }

    func post(_ route: String, _ fields: [String: PictureJSON]) async throws -> Answer {
        try await call("POST", "/lightroom/" + route, .object(fields.merging(["session": .string(session)]) { $1 }))
    }

    private func poll() async {
        while !Task.isCancelled {
            guard let answer = try? await call("GET", "/lightroom/jobs?session=" + session), answer.status == 200 else { return }
            polls += 1
            for job in answer.body["jobs"]?.array ?? [] {
                jobs.append(job)
                if ignored.contains(job["type"]!.string!) { continue }
                var result: [String: PictureJSON] = ["job": job["id"]!]
                if let answer = perform(job) { result["ok"] = .bool(true); result["result"] = answer } else { result["ok"] = .bool(false); result["error"] = .string("It failed.") }
                _ = try? await post("results", result)
            }
        }
    }

    private func revision(_ photo: Photo) -> String { "\(photo.edits):\(photo.width)x\(photo.height)" }
    private func hash(_ photo: Photo) -> String { "develop-\(photo.develop)" }

    private func perform(_ job: PictureJSON) -> PictureJSON? {
        switch job["type"]!.string! {
        case "watch": watched = job["uuids"]!.array!.compactMap(\.string); return .object([:])
        case "selection": return .object(["catalog": .string(Self.catalog), "photos": .array(selection.map { .object(["uuid": .string($0), "name": .string("a.ARW")]) })])
        case "show":
            let uuids = job["uuids"]!.array!.compactMap(\.string)
            selection = uuids.filter { photos[$0] != nil }
            return .object(["shown": .number(Double(selection.count)), "missing": .array(uuids.filter { photos[$0] == nil }.map(PictureJSON.string))])
        case "metadata":
            var rows: [PictureJSON] = [], missing: [PictureJSON] = []
            for asked in job["photos"]!.array! {
                guard let photo = photos[asked["uuid"]!.string!] else { missing.append(asked["uuid"]!); continue }
                var row: [String: PictureJSON] = ["uuid": asked["uuid"]!, "revision": .string(revision(photo)), "width": .number(Double(photo.width)), "height": .number(Double(photo.height)), "captured": .string(photo.captured)]
                row["gps"] = photo.gps.map { .object(["latitude": .number($0.0), "longitude": .number($0.1)]) }
                if asked["known"]?.string != revision(photo) { row["developHash"] = .string(hash(photo)) }
                row["title"] = photo.title.map(PictureJSON.string)
                row["rating"] = photo.rating.map { .number(Double($0)) }
                rows.append(.object(row))
            }
            return .object(["photos": .array(rows), "missing": .array(missing)])
        case "thumbnails": return pictures(job, job["photos"]!.array!.map { ($0["uuid"]!.string!, $0["known"]?.string) }, list: "thumbnails")
        case "render": return pictures(job, job["uuids"]!.array!.map { ($0.string!, nil) }, list: "renders")
        default: return nil
        }
    }

    private func pictures(_ job: PictureJSON, _ asked: [(uuid: String, known: String?)], list: String) -> PictureJSON {
        let kept = list == "thumbnails"
        var made: [PictureJSON] = [], missing: [PictureJSON] = [], failed: [PictureJSON] = []
        for (uuid, known) in asked {
            guard let photo = photos[uuid] else { missing.append(.string(uuid)); continue }
            if kept, refused.contains(uuid) { failed.append(.object(["uuid": .string(uuid), "error": .string("error loading thumb")])); continue }
            let edge = job["size"]?.string == "full" ? max(photo.width, photo.height) : 1440, scale = Double(edge) / Double(max(photo.width, photo.height))
            let file = (outside ?? URL(fileURLWithPath: job["folder"]!.string!)).appendingPathComponent(uuid + ".jpg")
            try? testPicture(Int(Double(photo.width) * scale), Int(Double(photo.height) * scale), kept ? keptColor[uuid] ?? photo.color : photo.color).write(to: file)
            var state: [String: PictureJSON] = ["revision": .string(revision(photo))]
            if !kept || known != revision(photo) { state["developHash"] = .string(hash(photo)) }
            let before = state
            if !kept, ratedMeanwhile.remove(uuid) != nil {
                photos[uuid]!.edits += 1
                state["revision"] = .string(revision(photos[uuid]!))
            }
            made.append(.object(["uuid": .string(uuid), "file": .string(file.path), "before": kept ? .object(["revision": state["revision"]!]) : .object(before), "after": .object(state)]))
        }
        return .object([list: .array(made), "missing": .array(missing), kept ? "refused" : "failed": .array(failed)])
    }
}
