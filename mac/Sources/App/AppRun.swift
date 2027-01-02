import Foundation

/// What kind of run this is. The first lines of main.swift make it, and only what is put together at launch (`AppServices`) goes by it: no window, document or service asks for it.
struct AppRun: Sendable {
    /// The app as users have it (`IMAGEFLOW_RELEASE`, of Xcode's Release configuration, which `mac/build.sh --release` builds). The flag reaches no package.
    let isRelease: Bool
    /// The process was started as a check. That may also be a release build, which then keeps off the user's folders, and is no check otherwise.
    let isAsked: Bool
    /// The variables that checks and development set. A release has none, whatever it is started with.
    let environment: [String: String]

    init(isRelease: Bool, environment: [String: String]) {
        self.isRelease = isRelease
        isAsked = environment["IMAGEFLOW_TEST_CONTROL"] == "1"
        self.environment = isRelease ? [:] : environment
    }

    /// A check drives the app.
    var isCheck: Bool { !isRelease && isAsked }
    /// The app that somebody works with, and no build, check or trial of it.
    var isUsersApp: Bool { isRelease && !isAsked }
    /// A variable that is set and not empty.
    subscript(name: String) -> String? { environment[name].flatMap { $0.isEmpty ? nil : $0 } }
    func folder(_ name: String) -> URL? { self[name].map { URL(fileURLWithPath: $0, isDirectory: true) } }
}
