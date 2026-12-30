import Foundation
import ImageFlowBookCore

/// The folder of a copy of the app that Xcode started for the tests in it. The test plan ImageFlowApp gives all copies the same `IMAGEFLOW_TEST_FOLDER`, and runs several at once:
/// each takes a folder in there with the number of its process, for all that it would else be told one by one.
enum TestFolder {
    /// The arguments that the app goes on with. Called before anything asks for its folders.
    static func arguments(_ given: [String]) -> [String] {
        guard CheckMode.isOn, let all = CheckMode.environment["IMAGEFLOW_TEST_FOLDER"], !all.isEmpty else { return given }
        let files = FileManager.default, parent = URL(fileURLWithPath: all, isDirectory: true).standardizedFileURL
        // Those of copies that have ended. `kill` with 0 only asks.
        for name in (try? files.contentsOfDirectory(atPath: parent.path)) ?? [] {
            if let process = pid_t(name), process == getpid() || kill(process, 0) != 0 { try? files.removeItem(at: parent.appendingPathComponent(name)) }
        }
        let own = parent.appendingPathComponent(String(getpid()), isDirectory: true)
        try? files.createDirectory(at: own, withIntermediateDirectories: true)
        for (name, place) in [("IMAGEFLOW_TEST_HOME", "home"), ("IMAGEFLOW_PREVIEW_CACHE", "cache"), ("IMAGEFLOW_FAKE_PHOTOS", "photos.json")] { setenv(name, own.appendingPathComponent(place).path, 1) }
        return given + ["user-data", "settings", "state", "copies", "work"].flatMap { ["--" + $0, own.appendingPathComponent($0).path] }
    }
}
