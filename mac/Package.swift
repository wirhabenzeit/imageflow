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
        .library(name: "ImageFlowModules", targets: ["ImageFlowConcurrency", "ImageFlowLocations", "ImageFlowPictures", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowBookRules", "ImageFlowBookDocument", "ImageFlowEditing",
            "ImageFlowTemplateCompiler", "ImageFlowBookTemplate", "ImageFlowLibrary", "ImageFlowBookPages", "ImageFlowSync", "ImageFlowSyncCloudKit", "ImageFlowSyncSchedule", "ImageFlowSyncSetup", "ImageFlowSyncConnection",
            "ImageFlowBookCheck", "ImageFlowAgents", "ImageFlowAgentLink", "ImageFlowAgentTools", "ImageFlowUI", "ImageFlowUpdates", "ImageFlowPageChannel", "ImageFlowPhotosLibrary", "ImageFlowMacViews",
            "ImageFlowAppSupport", "ImageFlowOpenBook", "ImageFlowWebPages", "ImageFlowLegacyImport"]),
        // What a future iPad app would share, to build for the iOS simulator as a whole. This is the list of the portable modules, and the only one:
        // mac/check-ios.mjs reads it and builds the scheme of this name. Nothing of the Electron app is in it: the Mac adds that (mac/Sources/App/DocumentLaunch+Legacy.swift).
        .library(name: "ImageFlowPortable", targets: ["ImageFlowConcurrency", "ImageFlowLocations", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowPictures", "ImageFlowPageChannel", "ImageFlowTemplateCompiler", "ImageFlowBookRules", "ImageFlowBookDocument",
            "ImageFlowEditing", "ImageFlowBookTemplate", "ImageFlowBookPages", "ImageFlowBookCheck", "ImageFlowSync", "ImageFlowSyncCloudKit", "ImageFlowSyncSchedule", "ImageFlowLibrary",
            "ImageFlowSyncSetup", "ImageFlowSyncConnection", "ImageFlowAppSupport", "ImageFlowUI", "ImageFlowOpenBook", "ImageFlowPhotosLibrary", "ImageFlowWebPages"]),
    ],
    targets: [
        .target(name: "ImageFlowOpenBook", dependencies: ["ImageFlowConcurrency", "ImageFlowLocations", "ImageFlowBook", "ImageFlowBookCheck", "ImageFlowBookCore", "ImageFlowBookDocument", "ImageFlowBookPages", "ImageFlowBookRules", "ImageFlowBookTemplate", "ImageFlowEditing",
            "ImageFlowLibrary", "ImageFlowPageChannel", "ImageFlowPhotosLibrary", "ImageFlowPictures", "ImageFlowSync", "ImageFlowSyncSchedule", "ImageFlowTemplateCompiler"], path: "Sources/OpenBook"),
        // The pages of a book in WebKit: an iPad has no other engine, and the Mac app shows books with it where the user asks for it.
        .target(name: "ImageFlowWebPages", dependencies: ["ImageFlowAppSupport", "ImageFlowBookCore", "ImageFlowConcurrency", "ImageFlowOpenBook", "ImageFlowPageChannel"], path: "Sources/WebPages"),
        .target(name: "ImageFlowUI", dependencies: ["ImageFlowConcurrency", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowEditing", "ImageFlowLibrary", "ImageFlowPageChannel", "ImageFlowPictures", "ImageFlowSync", "ImageFlowSyncSchedule", "ImageFlowSyncSetup"], path: "Sources/UI"),
        // Only on the Mac: an iPad gets its updates from the App Store.
        .target(name: "ImageFlowUpdates", dependencies: ["ImageFlowBookCore", "ImageFlowUI"], path: "Sources/Updates"),
        .target(name: "ImageFlowPageChannel", path: "Sources/Protocol"),
        .target(name: "ImageFlowPhotosLibrary", dependencies: ["ImageFlowConcurrency", "ImageFlowPageChannel", "ImageFlowBookCore", "ImageFlowPictures"], path: "Sources/Photos"),
        // The fake of the Photos library, for tests. In no product: the app compiles the file into itself (ImageFlow.xcodeproj), so a release is without it.
        .target(name: "ImageFlowPhotosFake", dependencies: ["ImageFlowPageChannel", "ImageFlowPhotosLibrary"], path: "Sources/PhotosFake"),
        // What tests read of the panes and sheets of ImageFlowUI, and how they press their controls. In no product, as the fake of the Photos library.
        .target(name: "ImageFlowUIChecks", dependencies: ["ImageFlowBookCore", "ImageFlowLibrary", "ImageFlowSync", "ImageFlowSyncSetup", "ImageFlowUI"], path: "Sources/UIChecks"),
        .target(name: "ImageFlowMacViews", dependencies: ["ImageFlowPageChannel", "ImageFlowBookCore", "ImageFlowPictures", "ImageFlowUI"], path: "Sources/MacViews"),
        .target(name: "ImageFlowAppSupport", path: "Sources/AppSupport"),
        // How tasks wait for each other. Every module may use it.
        .target(name: "ImageFlowConcurrency", path: "Sources/Concurrency"),
        // Where files outside a book are, and the access to them.
        .target(name: "ImageFlowLocations", path: "Sources/Locations"),
        .target(name: "ImageFlowPictures", dependencies: ["ImageFlowConcurrency", "ImageFlowLocations"], path: "Sources/Pictures"),
        .target(name: "ImageFlowBook", dependencies: ["ImageFlowConcurrency", "ImageFlowLocations", "ImageFlowBookCore"], path: "Sources/Book"),
        .target(name: "ImageFlowBookCore", path: "Sources/BookCore"),
        // All that reads what the Electron app left on a Mac. It goes from the app whole (#803).
        .target(name: "ImageFlowLegacyImport", dependencies: ["ImageFlowConcurrency", "ImageFlowBook", "ImageFlowLibrary", "ImageFlowSyncSetup"], path: "Sources/LegacyImport"),
        .target(name: "ImageFlowBookRules", dependencies: ["ImageFlowConcurrency", "ImageFlowBook", "ImageFlowBookCore"], path: "Sources/BookRules"),
        .target(name: "ImageFlowBookDocument", dependencies: ["ImageFlowBook"], path: "Sources/BookDocument"),
        .target(name: "ImageFlowEditing", dependencies: ["ImageFlowConcurrency", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowBookRules"], path: "Sources/Editing"),
        .target(name: "ImageFlowTemplateCompiler", dependencies: ["ImageFlowConcurrency", "ImageFlowBookCore"], path: "Sources/TemplateCompiler"),
        .target(name: "ImageFlowBookTemplate", dependencies: ["ImageFlowConcurrency", "ImageFlowBook", "ImageFlowTemplateCompiler"], path: "Sources/BookTemplate"),
        .target(name: "ImageFlowLibrary", dependencies: ["ImageFlowConcurrency", "ImageFlowLocations", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowBookRules", "ImageFlowTemplateCompiler", "ImageFlowSync", "ImageFlowSyncSchedule"], path: "Sources/Library"),
        .target(name: "ImageFlowBookPages", dependencies: ["ImageFlowConcurrency", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowPictures", "ImageFlowTemplateCompiler"], path: "Sources/BookPages"),
        // What the Book check says of what pages found: for the app's panel, the notice of an export and the agents' tools.
        .target(name: "ImageFlowBookCheck", dependencies: ["ImageFlowBookCore", "ImageFlowBookPages", "ImageFlowPageChannel"], path: "Sources/BookCheck"),
        .target(name: "ImageFlowSync", dependencies: ["ImageFlowConcurrency", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowBookRules"], path: "Sources/Sync", exclude: ["CloudKit"]),
        .target(name: "ImageFlowSyncCloudKit", dependencies: ["ImageFlowConcurrency", "ImageFlowSync"], path: "Sources/Sync/CloudKit"),
        .target(name: "ImageFlowSyncSchedule", dependencies: ["ImageFlowConcurrency", "ImageFlowSync", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowPictures"], path: "Sources/SyncSchedule"),
        .target(name: "ImageFlowSyncSetup", dependencies: ["ImageFlowConcurrency", "ImageFlowSync", "ImageFlowSyncSchedule", "ImageFlowBook", "ImageFlowBookCore"], path: "Sources/SyncSetup"),
        // The one place that chooses iCloud: the settings, their views and the agents' tools are without CloudKit.
        .target(name: "ImageFlowSyncConnection", dependencies: ["ImageFlowSync", "ImageFlowSyncCloudKit", "ImageFlowSyncSchedule", "ImageFlowSyncSetup"], path: "Sources/SyncConnection"),
        // File by file: a bundle for iOS with a folder of the name Resources cannot be signed.
        .target(name: "ImageFlowAgents", dependencies: ["ImageFlowBookCore"], path: "Sources/Agents",
            resources: [.copy("Resources/template-api.json")]),
        .target(name: "ImageFlowAgentLink", dependencies: ["ImageFlowConcurrency", "ImageFlowAgents", "ImageFlowBookCore"], path: "Sources/AgentLink"),
        .target(name: "ImageFlowAgentTools", dependencies: ["ImageFlowConcurrency", "ImageFlowLocations", "ImageFlowLibrary", "ImageFlowSync", "ImageFlowSyncSchedule", "ImageFlowSyncSetup", "ImageFlowAgents", "ImageFlowBook", "ImageFlowBookCheck", "ImageFlowBookCore", "ImageFlowBookPages", "ImageFlowBookRules", "ImageFlowEditing", "ImageFlowPageChannel", "ImageFlowPictures", "ImageFlowTemplateCompiler"], path: "Sources/AgentTools"),
        .testTarget(name: "UITests", dependencies: ["ImageFlowUI", "ImageFlowUIChecks", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowEditing", "ImageFlowLibrary", "ImageFlowPageChannel", "ImageFlowSyncSchedule", "ImageFlowSyncSetup"], path: "Tests/UITests"),
        .testTarget(name: "UpdatesTests", dependencies: ["ImageFlowUpdates", "ImageFlowBookCore", "ImageFlowUI"], path: "Tests/UpdatesTests"),
        .testTarget(name: "CanvasTests", dependencies: ["ImageFlowBookCore", "ImageFlowPageChannel", "ImageFlowMacViews", "ImageFlowPictures", "ImageFlowUI"], path: "Tests/CanvasTests"),
        .testTarget(name: "PhotosTests", dependencies: ["ImageFlowPhotosLibrary", "ImageFlowPhotosFake"], path: "Tests/PhotosTests"),
        .testTarget(name: "DocumentTests", dependencies: ["ImageFlowAppSupport"], path: "Tests/DocumentTests"),
        .testTarget(name: "NavigationTests", dependencies: ["ImageFlowAppSupport"], path: "Tests/NavigationTests"),
        .testTarget(name: "PicturesTests", dependencies: ["ImageFlowLocations", "ImageFlowPictures", "ImageFlowPhotosLibrary", "ImageFlowPhotosFake"], path: "Tests/PicturesTests", exclude: ["Fixtures"]),
        .testTarget(name: "BookTests", dependencies: ["ImageFlowConcurrency", "ImageFlowBookCore", "ImageFlowLocations", "ImageFlowBook", "ImageFlowLegacyImport"], path: "Tests/BookTests"),
        .testTarget(name: "LegacyImportTests", dependencies: ["ImageFlowLegacyImport", "ImageFlowBook", "ImageFlowLibrary", "ImageFlowSyncSetup", "ImageFlowUI"], path: "Tests/LegacyImportTests"),
        .testTarget(name: "BookCoreTests", dependencies: ["ImageFlowBookCore"], path: "Tests/BookCoreTests", exclude: ["Fixtures"]),
        .testTarget(name: "BookRulesTests", dependencies: ["ImageFlowConcurrency", "ImageFlowBookRules", "ImageFlowBook", "ImageFlowBookCore"], path: "Tests/BookRulesTests"),
        .testTarget(name: "BookDocumentTests", dependencies: ["ImageFlowBookDocument", "ImageFlowBook", "ImageFlowBookCore"], path: "Tests/BookDocumentTests"),
        .testTarget(name: "EditingTests", dependencies: ["ImageFlowConcurrency", "ImageFlowEditing", "ImageFlowLegacyImport", "ImageFlowBookRules", "ImageFlowBook", "ImageFlowBookCore"], path: "Tests/EditingTests", exclude: ["Fixtures"]),
        .testTarget(name: "BookTemplateTests", dependencies: ["ImageFlowBookTemplate", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowTemplateCompiler"], path: "Tests/BookTemplateTests"),
        .testTarget(name: "LibraryTests", dependencies: ["ImageFlowLibrary", "ImageFlowAgentTools", "ImageFlowAgents", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowTemplateCompiler"], path: "Tests/LibraryTests"),
        .testTarget(name: "BookPagesTests", dependencies: ["ImageFlowBookPages", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowPictures", "ImageFlowTemplateCompiler"], path: "Tests/BookPagesTests", exclude: ["Fixtures"]),
        .testTarget(name: "BookCheckTests", dependencies: ["ImageFlowBookCheck", "ImageFlowBookCore", "ImageFlowBookPages", "ImageFlowPageChannel"], path: "Tests/BookCheckTests"),
        .testTarget(name: "TemplateCompilerTests", dependencies: ["ImageFlowTemplateCompiler"], path: "Tests/TemplateCompilerTests", exclude: ["Fixtures"]),
        .testTarget(name: "SyncTests", dependencies: ["ImageFlowLocations", "ImageFlowAgentTools", "ImageFlowAgents", "ImageFlowLibrary", "ImageFlowTemplateCompiler", "ImageFlowSync", "ImageFlowSyncSchedule", "ImageFlowSyncSetup", "ImageFlowSyncConnection", "ImageFlowSyncCloudKit", "ImageFlowPictures", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowBookRules"], path: "Tests/SyncTests"),
        .testTarget(name: "AgentsTests", dependencies: ["ImageFlowAgents", "ImageFlowBookCore"], path: "Tests/AgentsTests", exclude: ["Fixtures"]),
        .testTarget(name: "AgentToolsTests", dependencies: ["ImageFlowConcurrency", "ImageFlowAgentTools", "ImageFlowAgents", "ImageFlowEditing", "ImageFlowBookCheck", "ImageFlowBookPages", "ImageFlowBookRules", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowPageChannel", "ImageFlowPictures", "ImageFlowTemplateCompiler"], path: "Tests/AgentToolsTests", exclude: ["Fixtures"]),
        .testTarget(name: "AgentLinkTests", dependencies: ["ImageFlowAgentLink", "ImageFlowAgents", "ImageFlowBookCore"], path: "Tests/AgentLinkTests"),
        .testTarget(name: "OpenBookTests", dependencies: ["ImageFlowOpenBook", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowBookRules", "ImageFlowBookTemplate", "ImageFlowEditing", "ImageFlowPageChannel", "ImageFlowTemplateCompiler", "ImageFlowUI"], path: "Tests/OpenBookTests"),
        .testTarget(name: "WebPagesTests", dependencies: ["ImageFlowWebPages", "ImageFlowBookPages", "ImageFlowOpenBook", "ImageFlowPageChannel"], path: "Tests/WebPagesTests"),
        // For ImageFlowAppTests of ImageFlow.xcodeproj, whose host is the app. Here they are only compiled, and skip themselves.
        .testTarget(name: "AppTests", path: "Tests/AppTests", exclude: ["ImageFlowApp.xctestplan"]),
    ],
    swiftLanguageModes: [.v6]
)
