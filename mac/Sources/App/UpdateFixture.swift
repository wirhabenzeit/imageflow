#if !IMAGEFLOW_RELEASE
import AppKit
import ImageFlowBookCore
import ImageFlowUI

/// What mac/checks/upgrade.mjs and mac/checks/handover.mjs put into the apps they make, as `update-fixture.json` in their resources: a feed on this Mac, and with which arguments and variables the app is a check. An app that an
/// update has replaced is opened by Sparkle, without any: it starts itself again with these, before it looks at a folder of the user. Not compiled into a release build.
struct UpdateFixture: Decodable {
    let base: URL, environment: [String: String], arguments: [String], state: String

    static let current: UpdateFixture? = Bundle.main.url(forResource: "update-fixture", withExtension: "json").map { file in
        // One that cannot be read must not become an app that uses the user's folders.
        do { return try JSONDecoder().decode(UpdateFixture.self, from: Data(contentsOf: file)) } catch { fatalError("update-fixture.json: \(error)") }
    }

    /// Before anything asks whether this is a check.
    static func begin() {
        guard let current, ProcessInfo.processInfo.environment["IMAGEFLOW_TEST_CONTROL"] != "1", let program = Bundle.main.executablePath else { return }
        for (name, value) in current.environment.merging(["IMAGEFLOW_TEST_CONTROL": "1"], uniquingKeysWith: { $1 }) { setenv(name, value, 1) }
        var arguments: [UnsafeMutablePointer<CChar>?] = ([program] + current.arguments).map { strdup($0) } + [nil]
        execv(program, &arguments)
        fatalError("The check's app could not start itself again")
    }

    /// Keeps the app's own check of an archive from ending while the file `<state>.hold` is there.
    func holdVerification() async { while FileManager.default.fileExists(atPath: state + ".hold") { try? await Task.sleep(for: .milliseconds(100)) } }

    /// Says to the check, again and again, which app runs and how its update goes: an app that Sparkle has opened has nobody at its standard input. For the same reason it presses the
    /// button of the updates that the file `<state>.press` names, once it is there.
    @MainActor func report(_ state: UpdatesState) {
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated {
                let press = URL(fileURLWithPath: self.state + ".press")
                if let title = try? String(contentsOf: press, encoding: .utf8), state.press(title) { try? FileManager.default.removeItem(at: press) }
                let now: [String: Any] = ["process": Int(getpid()), "version": SettingsWindow.version, "bundle": Bundle.main.bundlePath, "update": "\(state.phase)", "userData": (NSApp.delegate as? DocumentAppDelegate)?.services.launch.userData.path ?? "",
                                          "books": NSDocumentController.shared.documents.compactMap { $0.fileURL?.path }]
                try? JSONSerialization.data(withJSONObject: now).write(to: URL(fileURLWithPath: self.state), options: .atomic)
            }
        }
    }
}
#endif
