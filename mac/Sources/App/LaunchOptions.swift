import Foundation

/// The folder of a run for what it makes and does not keep, such as the pictures of the sheets.
struct LaunchOptions {
    let work: URL
    /// The app made it itself: it goes when the app quits.
    var isOwnWork = false

    init(work: URL) { self.work = work }

    /// `--work DIR`, or a folder of its own.
    init(_ arguments: [String]) {
        if let index = arguments.firstIndex(of: "--work"), arguments.indices.contains(index + 1) {
            work = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        } else {
            isOwnWork = true
            work = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-native-" + UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        }
    }
}
