#if !IMAGEFLOW_RELEASE
import Foundation

/// The folder of a copy of the app that Xcode started for the tests in it. The test plan ImageFlowApp gives all copies the same `IMAGEFLOW_TEST_FOLDER`, and runs several at once:
/// each takes a folder in there with the number of its process, for all that it would else be told one by one.
enum TestFolder {
    /// The run and the arguments that the app goes on with. Called before anything asks for its folders.
    static func own(_ run: AppRun, _ given: [String]) -> (AppRun, [String]) {
        guard run.isCheck, let parent = run.folder("IMAGEFLOW_TEST_FOLDER")?.standardizedFileURL else { return (run, given) }
        let files = FileManager.default
        // Those of copies that have ended. `kill` with 0 only asks.
        for name in (try? files.contentsOfDirectory(atPath: parent.path)) ?? [] {
            if let process = pid_t(name), process == getpid() || kill(process, 0) != 0 { try? files.removeItem(at: parent.appendingPathComponent(name)) }
        }
        let own = parent.appendingPathComponent(String(getpid()), isDirectory: true)
        try? files.createDirectory(at: own, withIntermediateDirectories: true)
        var environment = run.environment
        for (name, place) in [("IMAGEFLOW_TEST_HOME", "home"), ("IMAGEFLOW_PREVIEW_CACHE", "cache"), ("IMAGEFLOW_FAKE_PHOTOS", "photos.json")] { environment[name] = own.appendingPathComponent(place).path }
        return (AppRun(isRelease: false, environment: environment), given + ["user-data", "settings", "state", "copies", "work"].flatMap { ["--" + $0, own.appendingPathComponent($0).path] })
    }
}
#endif
