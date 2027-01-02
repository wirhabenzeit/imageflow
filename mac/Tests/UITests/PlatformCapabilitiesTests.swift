#if os(macOS)
import ImageFlowPictures
import AppKit
import ImageFlowSettings
import ImageFlowUIChecks
#endif
@testable import ImageFlowBookCore
@testable import ImageFlowSync
import ImageFlowSyncSetup
import SwiftUI
import XCTest
@testable import ImageFlowUI

/// What the shared views say and offer on a Mac, to the letter as before, and on an iPad.
@MainActor
final class PlatformCapabilitiesTests: XCTestCase {
    private func words(_ platform: PlatformCapabilities) -> [String] {
        [platform.booksHere, platform.booksElsewhere, platform.openHelp, platform.templatesHelp, platform.setUpSyncHelp, platform.renamingNote, WelcomeBook.Action.showInFinder.title(on: platform),
         TemplatesState.Action.showInFinder.title(on: platform), platform.stopSyncing, platform.keepOriginals, platform.syncNote, platform.syncAutomaticallyHelp]
    }

    func testTheWordsOfAMacAndOfAnIPad() {
        XCTAssertEqual(words(.macOS), [
            "On This Mac", "Not on This Mac", "Open a book on this Mac", "Browse, import and export templates", "Keep books the same on your Macs", "The title is the book’s own name. Its file keeps its name in the Finder.",
            "Show in Finder", "Show in Finder", "Stop Syncing on This Mac…", "Keep originals on this Mac",
            "Keeps books and your imported templates the same on your Macs. Choosing a storage merges the templates there with those of this Mac. A book syncs once you choose File → Sync → Start Syncing for it.",
            "Books take changes from your other Macs when they open or come to the front, and send their own after you stop editing and when they close. A book changed on two Macs waits for File → Sync → Sync Now.",
        ])
        XCTAssertEqual(Array(words(.iPadOS).prefix(10)), [
            "On This iPad", "Not on This iPad", "Open a book on this iPad", "Browse templates", "Keep books the same on your devices", "The title is the book’s own name. Its file keeps its name in Files.",
            "Show in Files", "Show in Files", "Stop Syncing on This iPad…", "Keep originals on this iPad",
        ])
        for text in words(.iPadOS) { XCTAssertFalse(text.contains("Mac") || text.contains("Finder"), text) }
        // Every other command is called the same.
        for platform in [PlatformCapabilities.macOS, .iPadOS] {
            XCTAssertEqual(WelcomeBook.Action.allCases.filter { $0 != .showInFinder }.map { $0.title(on: platform) }, WelcomeBook.Action.allCases.filter { $0 != .showInFinder }.map(\.rawValue))
        }
        XCTAssertEqual(WelcomeBook.Action.allCases.map { $0.title(on: .macOS) }, WelcomeBook.Action.allCases.map(\.rawValue))
        XCTAssertEqual(TemplatesState.Action.allCases.map { $0.title(on: .macOS) }, TemplatesState.Action.allCases.map(\.rawValue))
    }

    /// Of the questions, the inspector, Manage Assets, Synced Books and the cards of Settings.
    private func otherWords(_ platform: PlatformCapabilities) -> [String] {
        func copying(_ names: String...) -> String {
            CopyQuestion(names.map { AssetItem(.text(.init()), source: $0, name: $0, fileName: $0, provider: .linked, state: .missing) }, on: platform).words?.detail ?? ""
        }
        func full(_ setting: SyncSetting) -> String { SyncStanding(setting, hasICloud: true, problem: nil, isConnected: true, summary: .idle, hasNoRoom: true, on: platform).text }
        return [copying("a.md"), copying("a.md", "b.md"), platform.textIsCopy, platform.unusedFilesNote, ManageAssetsModel(platform: platform).platform.showInFileBrowser, platform.syncBook("Coast"),
                LightroomFacts(isInstalled: false, isRunning: false, plugin: .missing).status(on: platform).text, SourceStatus(photos: "restricted", on: platform).text,
                full(.iCloud), full(.folder(URL(fileURLWithPath: "/sync"))), platform.keepBothHelp]
    }
    func testTheOtherViewsNameTheDevice() {
        let mac = [
            "It no longer follows its original file: later edits there won’t reach the book. The book grows by the size of the originals. The original of “a.md” is not on this Mac: the book’s own copy of it is used, which may be older. Undo does not take this back.",
            "They no longer follow their original files: later edits there won’t reach the book. The book grows by the size of the originals. The originals of “a.md”, “b.md” are not on this Mac: the book’s own copies of them are used, which may be older. Undo does not take this back.",
            "The original is not on this Mac. The book keeps a copy of the text.",
            "Left in the book by removed assets or undone imports. Nothing you can undo needs them. If the book is in a folder that other Macs change too, a file may have come before the book that uses it. Choose the files to move to the Trash.",
            "Show in Finder", "Sync “Coast” on this Mac", "Not installed on this Mac", "Access is restricted on this Mac",
            "Your iCloud storage is full. Changes that do not fit are saved on this Mac.", "The sync folder’s disk is full. Changes that do not fit are saved on this Mac.",
            "Saves this Mac’s version as a book of its own beside this one, and goes on with the other Mac’s version here.",
        ]
        XCTAssertEqual(otherWords(.macOS), mac)
        // Nothing else is said differently.
        XCTAssertEqual(otherWords(.iPadOS), mac.map { text in
            [("this Mac", "this iPad"), ("other Macs", "other devices"), ("other Mac", "other device"), ("Finder", "Files")].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        })
        #if os(macOS)
        // What is asked for without a platform is this one's.
        XCTAssertEqual(LightroomFacts(isInstalled: false, isRunning: false, plugin: .missing).status.text, "Not installed on this Mac")
        XCTAssertEqual(SourceStatus(photos: "restricted").text, "Access is restricted on this Mac")
        #endif
    }

    func testTheSidesOfAConflict() {
        let conflict = MergeConflict(id: "one", kind: .bookField, path: ["title"], location: "Title", label: "Title", localSummary: "Coast", remoteSummary: "Shore", winner: .local)
        func state(_ platform: PlatformCapabilities?) -> ConflictSheetState {
            let divergence = SyncDivergence(id: "d", title: "Coast", reason: .conflicts([conflict]), versions: [.init(id: "v", title: "Shore", savedAt: nil, mac: nil)], mac: nil, savedAt: nil, commonVersionAt: nil, suggestsCopy: false)
            return platform.map { ConflictSheetState(ConflictChoices(divergence), isNew: false, platform: $0) } ?? ConflictSheetState(ConflictChoices(divergence), isNew: false)
        }
        let rest = ["Keep Both", "Cancel", "Merge & Sync"]
        let mac = ["Keep This Mac Everywhere", "Use Other Mac Everywhere", "This Mac: Coast", "Other Mac: Shore", "Also save a backup copy of this Mac’s version"]
        let pad = ["Keep This iPad Everywhere", "Use Other Device Everywhere", "This iPad: Coast", "Other Device: Shore", "Also save a backup copy of this iPad’s version"]
        XCTAssertEqual(state(.macOS).buttonTitles, mac + rest)
        XCTAssertEqual(state(.iPadOS).buttonTitles, pad + rest)
        #if os(macOS)
        XCTAssertEqual(state(nil).buttonTitles, mac + rest)
        #endif
        for (platform, titles, others) in [(PlatformCapabilities.macOS, mac, pad), (.iPadOS, pad, mac)] {
            let state = state(platform)
            XCTAssertEqual(state.chosenTitles, [titles[0], titles[2]])
            XCTAssertTrue(state.press(title: titles[1]))
            XCTAssertTrue(state.press(title: titles[4]))
            XCTAssertEqual(state.chosenTitles, [titles[1], titles[3], titles[4]])
            XCTAssertTrue(state.press(title: titles[2]))
            XCTAssertEqual(state.chosenTitles, [titles[0], titles[2], titles[4]])
            for title in others { XCTAssertFalse(state.press(title: title), title) }
        }
    }

    func testWhatAnIPadDoesNotOffer() {
        #if os(macOS)
        XCTAssertEqual(PlatformCapabilities.current, .macOS)
        #else
        XCTAssertEqual(PlatformCapabilities.current, .iPadOS)
        #endif
        XCTAssertEqual(EnvironmentValues().platformCapabilities, .current)
        XCTAssertEqual(PlatformCapabilities.macOS.settingsPanes, SettingsPane.allCases)
        XCTAssertEqual(PlatformCapabilities.iPadOS.settingsPanes, [.general, .sources, .sync])
        XCTAssertEqual(TemplatesState.Action.all(on: .macOS, isBuiltIn: false), TemplatesState.Action.allCases)
        XCTAssertEqual(TemplatesState.Action.all(on: .macOS, isBuiltIn: true), [.newBook, .showInFinder, .export])
        XCTAssertEqual(TemplatesState.Action.all(on: .iPadOS, isBuiltIn: false), [.newBook, .showInFinder, .remove])

        func offers(_ platform: PlatformCapabilities) -> [String] {
            let model = ManageAssetsModel(platform: platform)
            func photo(_ id: String, _ state: PictureReport.State) -> AssetItem {
                var item = AssetItem(.photo(.init()), source: id, name: id, fileName: id, provider: .lightroom)
                (item.state, item.isOutOfDate, item.repairs) = (state, state == .available, state == .available ? [] : [.launch])
                return item
            }
            model.show([photo("here", .available), photo("away", .offline)])
            return model.buttons.map(\.title) + model.menu(for: [AssetKey(.photo, "here")]).joined().map(\.title)
        }
        XCTAssertEqual(offers(.macOS), ["Refresh 1 Photo from Lightroom Classic", "Open Lightroom Classic", "Copy All 2 into Book…", "Quick Look", "Copy into Book…", "Show in Finder", "Show in Lightroom Classic", "Refresh from Lightroom Classic", "Remove from Book"])
        XCTAssertEqual(offers(.iPadOS), ["Copy All 2 into Book…", "Quick Look", "Copy into Book…", "Show in Files", "Remove from Book"])
    }

    #if os(macOS)
    /// The panes themselves, by the height they ask for: without the updates, without Lightroom, and nothing of the agents.
    func testThePanesOfSettingsLeaveOutWhatAnIPadHasNot() {
        let state = AppSettingsState()
        state.agentApps = [AgentAppRow(id: "claude", name: "Claude")]
        func height(_ pane: SettingsPane, _ platform: PlatformCapabilities?) -> CGFloat {
            var found: CGFloat = 0
            let view = SettingsPaneView(pane, state: state) { found = $0 }, frame = NSRect(x: 0, y: 0, width: SettingsPaneView.width, height: 1200)
            let host = platform.map { NSHostingView(rootView: AnyView(view.environment(\.platformCapabilities, $0))) } ?? NSHostingView(rootView: AnyView(view))
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return found
        }
        for pane in SettingsPane.allCases { XCTAssertEqual(height(pane, nil), height(pane, .macOS), pane.title) }
        XCTAssertEqual(height(.sync, .iPadOS), height(.sync, .macOS), accuracy: 40)
        XCTAssertLessThan(height(.general, .iPadOS), height(.general, .macOS) - 80)
        XCTAssertLessThan(height(.sources, .iPadOS), height(.sources, .macOS) - 60)
        XCTAssertLessThan(height(.agents, .iPadOS), 60)
        XCTAssertGreaterThan(height(.agents, .macOS), 150)
    }
    #endif
}
