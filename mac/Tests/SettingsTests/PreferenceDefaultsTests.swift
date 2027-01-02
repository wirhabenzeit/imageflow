import XCTest
@testable import ImageFlowSettings

/// The preferences in the user's defaults, and how they got there from `preferences.json` of 1.2.0.
final class PreferenceDefaultsTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("preferences.json") }
    private var problems: [String] = []

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-defaults-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try FileManager.default.removeItem(at: folder)
    }

    /// Defaults that are in no file. `refuses`: what they do not take, as where something else decides the value. `stops` ends a copy after so many values, as a kill does.
    private final class Kept: UserDefaults {
        var values: [String: Any] = [:], refuses: Set<String> = [], managed: [String: Any] = [:], stops = Int.max
        override func object(forKey name: String) -> Any? { managed[name] ?? values[name] }
        override func integer(forKey name: String) -> Int { object(forKey: name) as? Int ?? 0 }
        override func objectIsForced(forKey key: String) -> Bool { managed[key] != nil }
        override func set(_ value: Any?, forKey name: String) { put(value, name) }
        override func removeObject(forKey name: String) { put(nil, name) }
        private func put(_ value: Any?, _ name: String) {
            guard !refuses.contains(name), stops > 0 else { return }
            stops -= 1
            values[name] = value
        }
    }
    private func launch(_ defaults: Kept) -> NativeSettings {
        nonisolated(unsafe) let test = self
        return NativeSettings(userData: folder, defaults: defaults) { test.problems.append($0) }
    }
    private func write(_ text: String) throws { try Data(text.utf8).write(to: file) }
    private let of120 = #"{"agentAccess":true,"appearance":"dark","automaticUpdates":false,"keepOriginals":false,"later":{"a":1},"showsBooksWithWebKit":true,"sync":{"kind":"icloud"},"syncAutomatically":false,"updateChannel":"beta"}"#

    func testWhat120HadIsCopiedOnceAndItsFileStaysAsItWas() throws {
        try write(of120)
        let defaults = Kept(), settings = launch(defaults)
        XCTAssertEqual(Set(defaults.values.keys), ["appearance", "automaticUpdates", "keepOriginals", "showsBooksWithWebKit", "syncAutomatically", "updateChannel", "preferencesVersion"])
        func all(_ settings: NativeSettings) -> [AnyHashable] {
            [settings.appearance, settings.automaticUpdates, settings.keepOriginals, settings.showsBooksWithWebKit, settings.syncAutomatically, settings.updateChannel, settings.agentAccess, settings.sync == .iCloud]
        }
        XCTAssertEqual(all(settings), [AppAppearance.dark, false, false, true, false, UpdateChannel?.some(.beta), true, true])
        XCTAssertEqual(String(decoding: try Data(contentsOf: file), as: UTF8.self), of120, "1.2.0 finds what it wrote")

        try settings.set(appearance: .system)
        try settings.set(automaticUpdates: true)
        XCTAssertEqual(String(decoding: try Data(contentsOf: file), as: UTF8.self), of120)
        // Neither another launch nor what the older version writes brings the old values back.
        try write(of120.replacingOccurrences(of: "beta", with: "stable"))
        let next = launch(defaults)
        XCTAssertEqual(all(next), [AppAppearance.system, true, false, true, false, UpdateChannel?.some(.beta), true, true])
        // What stays in the file is still changed there, and alone.
        try next.set(agentAccess: false)
        XCTAssertEqual(next.read()["appearance"] as? String, "dark")
        XCTAssertEqual(defaults.values["agentAccess"] as? Bool, nil)
        XCTAssertEqual(problems, [])
    }

    /// Killed after each of its steps: the file counts until all is there, and the next launch does all of it.
    func testACopyThatIsCutOffIsMadeAgain() throws {
        try write(of120)
        for steps in 0...NativeSettings.Preference.allCases.count {
            let defaults = Kept()
            defaults.stops = steps
            let cut = launch(defaults)
            XCTAssertFalse(defaults.values.keys.contains("preferencesVersion"))
            XCTAssertEqual([cut.appearance == .dark, cut.updateChannel == .beta, !cut.automaticUpdates, !cut.keepOriginals], [true, true, true, true], "after \(steps)")
            // Before the next launch the user went back to 1.2.0 and chose anew there.
            try write(#"{"appearance":"light","agentAccess":true}"#)
            defaults.stops = .max
            let next = launch(defaults)
            XCTAssertEqual([next.appearance == .light, next.updateChannel == nil, next.automaticUpdates, next.keepOriginals, next.agentAccess], [true, true, true, true, true], "after \(steps)")
            XCTAssertEqual(defaults.values["preferencesVersion"] as? Int, 1)
            try write(of120)
        }
        XCTAssertEqual(problems.count, NativeSettings.Preference.allCases.count + 1)
    }

    /// A file that cannot be read may say anything: nothing is chosen over it, and it is copied when it can be.
    func testAFileThatCannotBeReadIsCopiedLater() throws {
        try write(of120)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let defaults = Kept(), settings = launch(defaults)
        XCTAssertEqual(settings.appearance, .system)
        XCTAssertThrowsError(try settings.set(appearance: .light)) { XCTAssertTrue($0 is NativeSettings.Unreadable) }
        XCTAssertTrue(defaults.values.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        XCTAssertEqual(settings.appearance, .dark)
        try settings.set(syncAutomatically: true)
        XCTAssertEqual([settings.appearance == .dark, settings.updateChannel == .beta, settings.syncAutomatically], [true, true, true])
    }

    func testADamagedFileIsPutAsideByTheFirstChoice() throws {
        try write(#"{"appearance":"dark","#)
        let defaults = Kept(), settings = launch(defaults)
        XCTAssertEqual(settings.appearance, .system)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["preferences.json"], "a launch changes nothing")
        try settings.set(appearance: .light)
        XCTAssertEqual(launch(defaults).appearance, .light)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("preferences.damaged-") }.count, 1)
    }

    /// The file says that this app has settings of its own, by which the import of the Electron app goes. So the first choice makes it, and is none without it.
    func testTheFirstChoiceOfANewUserMakesTheFile() throws {
        let defaults = Kept(), settings = launch(defaults)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(defaults.values.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        XCTAssertThrowsError(try settings.set(appearance: .dark))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertEqual(settings.appearance, .system)
        try settings.set(appearance: .dark)
        XCTAssertEqual([settings.appearance, launch(defaults).appearance], [.dark, .dark])
        XCTAssertTrue(settings.read().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testAChoiceThatIsNotKeptIsNone() throws {
        let defaults = Kept(), settings = launch(defaults)
        try settings.set(appearance: .dark)
        defaults.refuses = ["appearance"]
        XCTAssertThrowsError(try settings.set(appearance: .light)) { XCTAssertEqual($0 as? NativeSettings.NotSaved, .init(isManaged: false)) }
        XCTAssertEqual([settings.appearance, launch(defaults).appearance], [.dark, .dark])
        defaults.refuses = []
        defaults.managed = ["appearance": "light"]
        XCTAssertEqual(settings.appearance, .light)
        XCTAssertThrowsError(try settings.set(appearance: .dark)) { XCTAssertEqual($0 as? NativeSettings.NotSaved, .init(isManaged: true)) }
        defaults.managed = [:]
        XCTAssertEqual(settings.appearance, .dark, "what the user chose before is not written over")
    }

    /// An app that was given a folder: nothing of it is in any defaults, and two of them have nothing in common.
    func testAFolderOfItsOwnHasEverything() throws {
        let settings = NativeSettings(userData: folder), other = NativeSettings(userData: folder.appendingPathComponent("other"))
        try settings.set(appearance: .dark)
        try settings.set(updateChannel: .beta)
        XCTAssertEqual(settings.read() as NSDictionary, ["appearance": "dark", "updateChannel": "beta"])
        XCTAssertEqual([other.appearance == .system, other.updateChannel == nil], [true, true])
    }

    /// With the real thing, in a suite of its own.
    func testTheDefaultsOfMacOSKeepThem() throws {
        let name = "ch.wirhabenzeit.imageflow.tests." + UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            defaults.synchronize()
            try? FileManager.default.removeItem(at: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(name).plist"))
        }
        try write(of120)
        let settings = NativeSettings(userData: folder, defaults: defaults)
        try settings.set(appearance: .light)
        let next = NativeSettings(userData: folder, defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        XCTAssertEqual([next.appearance == .light, next.automaticUpdates, next.updateChannel == .beta], [true, false, true])
        XCTAssertEqual(defaults.persistentDomain(forName: name)?["preferencesVersion"] as? Int, 1)
    }
}
