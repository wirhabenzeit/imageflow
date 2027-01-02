// swift-tools-version: 6.0
// The modules of the app build here, so `swift test` can reach them; the app target itself is built by build.sh and
// by ImageFlow.xcodeproj.
import PackageDescription

let package = Package(
    name: "ImageFlowMac",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        // For mac/AgentHelper, the program agents start.
        .library(name: "ImageFlowAgentLink", targets: ["ImageFlowAgents", "ImageFlowAgentLink", "ImageFlowBookCore"]),
        // For the app (ImageFlow.xcodeproj): the modules it imports.
        .library(name: "ImageFlowModules", targets: ["ImageFlowConcurrency", "ImageFlowLocations", "ImageFlowSettings", "ImageFlowPictures", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowEditing",
            "ImageFlowTemplateBundles", "ImageFlowTemplateCompiler", "ImageFlowLibrary", "ImageFlowBookPages", "ImageFlowSync", "ImageFlowSyncCloudKit", "ImageFlowSyncSchedule", "ImageFlowSyncSetup",
            "ImageFlowBookCheck", "ImageFlowAgents", "ImageFlowAgentLink", "ImageFlowAgentTools", "ImageFlowUI", "ImageFlowUpdates", "ImageFlowPageChannel", "ImageFlowPhotosLibrary", "ImageFlowMacViews",
            "ImageFlowAppSupport", "ImageFlowOpenBook", "ImageFlowPanels", "ImageFlowLiveEditor", "ImageFlowWebPages", "ImageFlowLegacyImport"]),
        // What a future iPad app would share, to build for the iOS simulator as a whole. This is the list of the portable modules, and the only one:
        // mac/check-ios.mjs reads it and builds the scheme of this name. Nothing of the Electron app is in it: the Mac adds that (mac/Sources/App/DocumentLaunch+Legacy.swift).
        .library(name: "ImageFlowPortable", targets: ["ImageFlowConcurrency", "ImageFlowLocations", "ImageFlowSettings", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowPictures", "ImageFlowPageChannel", "ImageFlowTemplateBundles",
            "ImageFlowEditing", "ImageFlowBookPages", "ImageFlowBookCheck", "ImageFlowSync", "ImageFlowSyncCloudKit", "ImageFlowSyncSchedule", "ImageFlowLibrary",
            "ImageFlowSyncSetup", "ImageFlowAppSupport", "ImageFlowUI", "ImageFlowOpenBook", "ImageFlowPanels", "ImageFlowLiveEditor", "ImageFlowPhotosLibrary", "ImageFlowWebPages"]),
    ],
    targets: [
        .target(name: "ImageFlowOpenBook", dependencies: ["ImageFlowConcurrency", "ImageFlowLocations", "ImageFlowBook", "ImageFlowBookCheck", "ImageFlowBookCore", "ImageFlowBookPages", "ImageFlowEditing", "ImageFlowLibrary", "ImageFlowPageChannel", "ImageFlowPhotosLibrary", "ImageFlowPictures", "ImageFlowSync", "ImageFlowSyncSchedule", "ImageFlowTemplateBundles"], path: "Sources/OpenBook"),
        // What the panels of a window show of an open book, read from the book and the declarations of its template. The views are in ImageFlowUI.
        .target(name: "ImageFlowPanels", dependencies: ["ImageFlowAppSupport", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowConcurrency", "ImageFlowEditing", "ImageFlowOpenBook", "ImageFlowPageChannel", "ImageFlowPictures", "ImageFlowUI"], path: "Sources/Panels"),
        // The sheet that is live in an editor's page: what the page tells of and is asked for, the picture of a sheet that leaves it, and the previews of the others. Whatever shows it, and
        // the engine, the app adds.
        .target(name: "ImageFlowLiveEditor", dependencies: ["ImageFlowAppSupport", "ImageFlowBookCore", "ImageFlowBookPages", "ImageFlowConcurrency", "ImageFlowOpenBook", "ImageFlowPageChannel", "ImageFlowPictures", "ImageFlowUI"], path: "Sources/LiveEditor"),
        // The pages of a book in WebKit: an iPad has no other engine, and the Mac app shows books with it where the user asks for it.
        .target(name: "ImageFlowWebPages", dependencies: ["ImageFlowAppSupport", "ImageFlowBookCore", "ImageFlowConcurrency", "ImageFlowOpenBook", "ImageFlowPageChannel"], path: "Sources/WebPages"),
        .target(name: "ImageFlowUI", dependencies: ["ImageFlowConcurrency", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowEditing", "ImageFlowLibrary", "ImageFlowPageChannel", "ImageFlowPictures", "ImageFlowSync", "ImageFlowSyncSchedule", "ImageFlowSyncSetup", "ImageFlowSettings", "ImageFlowBookCheck"], path: "Sources/UI"),
        // Only on the Mac: an iPad gets its updates from the App Store.
        .target(name: "ImageFlowUpdates", dependencies: ["ImageFlowBookCore", "ImageFlowSettings", "ImageFlowUI"], path: "Sources/Updates"),
        .target(name: "ImageFlowPageChannel", dependencies: ["ImageFlowBookCore"], path: "Sources/Protocol"),
        .target(name: "ImageFlowPhotosLibrary", dependencies: ["ImageFlowConcurrency", "ImageFlowBookCore", "ImageFlowPictures"], path: "Sources/Photos"),
        // The fake of the Photos library, for tests. In no product: the app compiles the file into itself (ImageFlow.xcodeproj), so a release is without it.
        .target(name: "ImageFlowPhotosFake", dependencies: ["ImageFlowPhotosLibrary"], path: "Sources/PhotosFake"),
        // What tests read of the panes and sheets of ImageFlowUI and how they press their controls, and what they change of a book's pages. In no product, as the fake of the Photos library.
        .target(name: "ImageFlowUIChecks", dependencies: ["ImageFlowBookCore", "ImageFlowBookPages", "ImageFlowLibrary", "ImageFlowOpenBook", "ImageFlowSettings", "ImageFlowSync", "ImageFlowSyncSetup", "ImageFlowUI"], path: "Sources/UIChecks"),
        .target(name: "ImageFlowMacViews", dependencies: ["ImageFlowBookCore", "ImageFlowPictures", "ImageFlowUI", "ImageFlowBookCheck"], path: "Sources/MacViews"),
        .target(name: "ImageFlowAppSupport", dependencies: ["ImageFlowBook"], path: "Sources/AppSupport"),
        // How tasks wait for each other. Every module may use it.
        .target(name: "ImageFlowConcurrency", path: "Sources/Concurrency"),
        // Where files outside a book are, and the access to them.
        .target(name: "ImageFlowLocations", path: "Sources/Locations"),
        // What the user has chosen, and where each choice is kept (docs/decisions/0021). It knows nothing of what the choices are for.
        .target(name: "ImageFlowSettings", path: "Sources/Settings"),
        .target(name: "ImageFlowPictures", dependencies: ["ImageFlowConcurrency", "ImageFlowLocations"], path: "Sources/Pictures"),
        .target(name: "ImageFlowBook", dependencies: ["ImageFlowConcurrency", "ImageFlowLocations", "ImageFlowBookCore"], path: "Sources/Book"),
        .target(name: "ImageFlowBookCore", path: "Sources/BookCore"),
        // All that reads what the Electron app left on a Mac. It goes from the app whole (#803).
        .target(name: "ImageFlowLegacyImport", dependencies: ["ImageFlowConcurrency", "ImageFlowBook", "ImageFlowLibrary", "ImageFlowSettings", "ImageFlowBookCore"], path: "Sources/LegacyImport"),
        .target(name: "ImageFlowEditing", dependencies: ["ImageFlowBook", "ImageFlowBookCore"], path: "Sources/Editing"),
        // The files of a template and its compiled bundle, with the cache of these, and what compiles and checks one, as interfaces: all that an app needs to show books whose bundle came with them.
        .target(name: "ImageFlowTemplateBundles", dependencies: ["ImageFlowBookCore"], path: "Sources/TemplateBundles"),
        // Only on the Mac: compiles templates, checks their types and bundles their packages with the esbuild and the TypeScript of the app, which are child processes.
        .target(name: "ImageFlowTemplateCompiler", dependencies: ["ImageFlowConcurrency", "ImageFlowBookCore", "ImageFlowTemplateBundles"], path: "Sources/TemplateCompiler"),
        .target(name: "ImageFlowLibrary", dependencies: ["ImageFlowConcurrency", "ImageFlowLocations", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowTemplateBundles", "ImageFlowSync", "ImageFlowSyncSchedule"], path: "Sources/Library"),
        .target(name: "ImageFlowBookPages", dependencies: ["ImageFlowConcurrency", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowPageChannel", "ImageFlowPictures", "ImageFlowTemplateBundles"], path: "Sources/BookPages"),
        // What the Book check says of what pages found: for the app's panel, the notice of an export and the agents' tools.
        .target(name: "ImageFlowBookCheck", dependencies: ["ImageFlowBookCore", "ImageFlowBookPages", "ImageFlowPageChannel"], path: "Sources/BookCheck"),
        .target(name: "ImageFlowSync", dependencies: ["ImageFlowConcurrency", "ImageFlowBook", "ImageFlowBookCore"], path: "Sources/Sync", exclude: ["CloudKit"]),
        .target(name: "ImageFlowSyncCloudKit", dependencies: ["ImageFlowConcurrency", "ImageFlowSync", "ImageFlowSyncSchedule", "ImageFlowSettings"], path: "Sources/Sync/CloudKit"),
        .target(name: "ImageFlowSyncSchedule", dependencies: ["ImageFlowConcurrency", "ImageFlowSync", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowPictures"], path: "Sources/SyncSchedule"),
        .target(name: "ImageFlowSyncSetup", dependencies: ["ImageFlowConcurrency", "ImageFlowSettings", "ImageFlowSync", "ImageFlowSyncSchedule", "ImageFlowBook", "ImageFlowBookCore"], path: "Sources/SyncSetup"),
        // File by file: a bundle for iOS with a folder of the name Resources cannot be signed.
        .target(name: "ImageFlowAgents", dependencies: ["ImageFlowBookCore"], path: "Sources/Agents",
            resources: [.copy("Resources/template-api.json")]),
        .target(name: "ImageFlowAgentLink", dependencies: ["ImageFlowAgents", "ImageFlowBookCore"], path: "Sources/AgentLink"),
        .target(name: "ImageFlowAgentTools", dependencies: ["ImageFlowConcurrency", "ImageFlowLocations", "ImageFlowLibrary", "ImageFlowSync", "ImageFlowSyncSchedule", "ImageFlowSyncSetup", "ImageFlowAgents", "ImageFlowBook", "ImageFlowBookCheck", "ImageFlowBookCore", "ImageFlowEditing", "ImageFlowPictures", "ImageFlowTemplateBundles"], path: "Sources/AgentTools"),
        .testTarget(name: "UITests", dependencies: ["ImageFlowUI", "ImageFlowUIChecks", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowEditing", "ImageFlowLibrary", "ImageFlowPageChannel", "ImageFlowSettings", "ImageFlowSyncSetup", "ImageFlowBookCheck", "ImageFlowPictures", "ImageFlowSync"], path: "Tests/UITests"),
        .testTarget(name: "SettingsTests", dependencies: ["ImageFlowSettings"], path: "Tests/SettingsTests"),
        .testTarget(name: "UpdatesTests", dependencies: ["ImageFlowSettings", "ImageFlowUpdates", "ImageFlowUI"], path: "Tests/UpdatesTests"),
        .testTarget(name: "CanvasTests", dependencies: ["ImageFlowBookCore", "ImageFlowPageChannel", "ImageFlowMacViews", "ImageFlowPictures", "ImageFlowUI"], path: "Tests/CanvasTests"),
        .testTarget(name: "PhotosTests", dependencies: ["ImageFlowPhotosLibrary", "ImageFlowPhotosFake"], path: "Tests/PhotosTests"),
        .testTarget(name: "AppSupportTests", dependencies: ["ImageFlowAppSupport", "ImageFlowBook", "ImageFlowBookCore"], path: "Tests/AppSupportTests"),
        .testTarget(name: "PicturesTests", dependencies: ["ImageFlowLocations", "ImageFlowPictures", "ImageFlowPhotosLibrary", "ImageFlowPhotosFake"], path: "Tests/PicturesTests", exclude: ["Fixtures"]),
        .testTarget(name: "BookTests", dependencies: ["ImageFlowConcurrency", "ImageFlowBookCore", "ImageFlowLocations", "ImageFlowBook", "ImageFlowLegacyImport"], path: "Tests/BookTests"),
        .testTarget(name: "LegacyImportTests", dependencies: ["ImageFlowLegacyImport", "ImageFlowLibrary", "ImageFlowSettings", "ImageFlowUI"], path: "Tests/LegacyImportTests"),
        .testTarget(name: "BookCoreTests", dependencies: ["ImageFlowBookCore"], path: "Tests/BookCoreTests", exclude: ["Fixtures"]),
        .testTarget(name: "EditingTests", dependencies: ["ImageFlowConcurrency", "ImageFlowEditing", "ImageFlowLegacyImport", "ImageFlowBook", "ImageFlowBookCore"], path: "Tests/EditingTests", exclude: ["Fixtures"]),
        .testTarget(name: "LibraryTests", dependencies: ["ImageFlowLibrary", "ImageFlowAgentTools", "ImageFlowAgents", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowTemplateBundles"], path: "Tests/LibraryTests"),
        .testTarget(name: "BookPagesTests", dependencies: ["ImageFlowBookPages", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowPageChannel", "ImageFlowPictures", "ImageFlowTemplateBundles"], path: "Tests/BookPagesTests", exclude: ["Fixtures"]),
        .testTarget(name: "BookCheckTests", dependencies: ["ImageFlowBookCheck", "ImageFlowBookCore", "ImageFlowBookPages", "ImageFlowPageChannel"], path: "Tests/BookCheckTests"),
        .testTarget(name: "TemplateCompilerTests", dependencies: ["ImageFlowTemplateBundles", "ImageFlowTemplateCompiler"], path: "Tests/TemplateCompilerTests", exclude: ["Fixtures"]),
        .testTarget(name: "SyncTests", dependencies: ["ImageFlowLocations", "ImageFlowAgentTools", "ImageFlowAgents", "ImageFlowLibrary", "ImageFlowTemplateBundles", "ImageFlowSync", "ImageFlowSyncSchedule", "ImageFlowSettings", "ImageFlowSyncSetup", "ImageFlowSyncCloudKit", "ImageFlowPictures", "ImageFlowBook", "ImageFlowBookCore"], path: "Tests/SyncTests"),
        .testTarget(name: "AgentsTests", dependencies: ["ImageFlowAgents", "ImageFlowBookCore"], path: "Tests/AgentsTests", exclude: ["Fixtures"]),
        .testTarget(name: "AgentToolsTests", dependencies: ["ImageFlowConcurrency", "ImageFlowAgentTools", "ImageFlowAgents", "ImageFlowEditing", "ImageFlowBookCheck", "ImageFlowBookPages", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowPageChannel", "ImageFlowPictures", "ImageFlowTemplateBundles"], path: "Tests/AgentToolsTests", exclude: ["Fixtures"]),
        .testTarget(name: "AgentLinkTests", dependencies: ["ImageFlowAgentLink", "ImageFlowAgents", "ImageFlowBookCore"], path: "Tests/AgentLinkTests"),
        .testTarget(name: "OpenBookTests", dependencies: ["ImageFlowUIChecks", "ImageFlowOpenBook", "ImageFlowPanels", "ImageFlowConcurrency", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowEditing", "ImageFlowPageChannel", "ImageFlowTemplateBundles", "ImageFlowUI", "ImageFlowBookCheck", "ImageFlowBookPages"], path: "Tests/OpenBookTests"),
        .testTarget(name: "LiveEditorTests", dependencies: ["ImageFlowLiveEditor", "ImageFlowBookCore", "ImageFlowBookPages", "ImageFlowConcurrency", "ImageFlowOpenBook", "ImageFlowPageChannel", "ImageFlowUI"], path: "Tests/LiveEditorTests"),
        .testTarget(name: "WebPagesTests", dependencies: ["ImageFlowWebPages", "ImageFlowBookPages", "ImageFlowLiveEditor", "ImageFlowOpenBook", "ImageFlowPageChannel"], path: "Tests/WebPagesTests"),
        // For ImageFlowAppTests of ImageFlow.xcodeproj, whose host is the app. Here they are only compiled, and skip themselves.
        .testTarget(name: "AppTests", path: "Tests/AppTests", exclude: ["ImageFlowApp.xctestplan"]),
    ],
    swiftLanguageModes: [.v6]
)
