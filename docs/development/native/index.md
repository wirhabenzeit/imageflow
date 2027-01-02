# How the native app works

What the parts of the app are, and how they work together. How to build, run and test it is in [`mac/README.md`](../../../mac/README.md). Paths such as `Sources/Book` and `web` are below `mac/`.

| Page | What is in it |
| --- | --- |
| [Template code](template-code.md) | What keeps the code of a template in, which sites it reaches, and how a template is compiled and checked. |
| [Pages and the live editor](pages-and-editor.md) | The browsers that draw the sheets, the live sheet, and the channel between the pages and the app. |
| [Pictures and linked files](pictures.md) | Where the pictures, texts and files of a book come from, and how they are drawn and printed. |
| [Documents and the window](documents-and-window.md) | Books as documents of the app, the template library, and the window of a book. |
| [The book store](book-store.md) | How a book is opened, saved and kept whole. |
| [The rules of a book](document-core.md) | The rules by which a book is read, edited and merged, and the queue that every edit goes through. |
| [The lists beside the system's own](list-comparison.md) | Why the sidebar and the asset strip place their own tiles, with measurements. |
| [Sync](sync.md) | The storage that books sync through, the engine, and when books sync. |
| [Agents](agents.md) | The tools that agents call, and how they reach the app. |

A file in `desktop/` and `src/App.tsx` are of the Electron app, on the branch [`maintenance/1.1`](https://github.com/wirhabenzeit/imageflow/tree/maintenance/1.1), whose books, settings and sync this app took over. It is named only where what it wrote or did still matters here.

## How the pieces work together

1. A book is opened by its `BookDocument`: `BookSession` reads it and takes its lock, `BookTemplate` compiles the template, and `TemplatePages` reads what it declares. The window shows the sheets
   the book has, with the previews kept from an earlier launch.
2. `SwiftPages` answers the pages. Previews are drawn two at a time in hidden pages: visible sheets first, then the
   selected one, then outwards. Sheets that still draw pictures are rendered again in pages of their own.
3. Selecting a sheet places the editor over it. Leaving it asks the page to finish, captures the live
   sheet as its new preview, and opens the next sheet. Only the latest selection opens.
4. Every edit, of a panel, a menu, the page or an agent, goes through the [edit queue](document-core.md#the-edit-queue) to the session. The page and the panels show it at once,
   the sheets slide to their new places, and only the spreads whose output can have changed are drawn again.

Every replacement preview is decoded before it is installed, so neither the canvas nor the sidebar flashes a
placeholder.

## Layout

| Path | What it is |
| --- | --- |
| `Sources/UI` | `ImageFlowUI`: the cross-platform SwiftUI views and `@Observable` models shared with a future iPad app (`BookWorkspace`, `BookChromeState`, `StatusBarContentView`, `EmptyBookContentView`, `BookCheckState`/`BookCheckPanelView`, `AssetStripModel` (what the asset strip lists: tab, search, filters, sort, sections), `AssetPhotoTile`/`AssetPhotoTileModel` (a photo of the strip, with its badges and its picture from `AssetThumbnailCache`), `AssetTextCard` and `AssetFileCard` (its texts and files), `AssetTilesModel`/`AssetTilesView` (the row of them: what is in sight, selected and scrolled to, over the places that `AssetTileLayout` works out), `AssetHeaderState`/`AssetHeaderContentView`, `AssetFilterState`/`AssetFilterContentView`, `EditBarDescription`/`EditBarContentView`, `BookTrustSheetView`, `AppSettingsState`/`SettingsPaneView`, `SyncedBooksContentView`, `ConflictSheetContentView`, `SidebarView`, `BookSettings`, `InspectorView`, `LayoutPickerModel`/`LayoutPickerView`, `SpreadContents`, `KeptContents`, `ParameterInspector`, `SelectedPhoto`, `SettingsModel`, `SettingViews`, `PanelMode`, `PanelPreferences`, `PanelSection`), and the logic behind the AppKit views of `ImageFlowMacViews` that needs no AppKit (`SheetLayout`, `SheetDetail`, `EditBarState`, `EditBarActions`, `PageMarkMemory`, `LayoutPreviewCache`, and how an `AssetState` is made of a book's sources). Compiles for both macOS 26 and iPadOS 18 (`node mac/check-ios.mjs`). |
| `Sources/MacViews/Canvas` | Part of `ImageFlowMacViews` (which also holds `Sidebar`, `Assets` and `Inspector`): `CanvasScrollView` and `SheetDocumentView`: sheets in a column or grid of a native scroll view, with captions, guides and hover outlines, pinch zoom, resizing that keeps the viewport on the same spot, scroll-to-sheet that decodes first, and reorder animation. `SheetImageCache` decodes downsampled previews off the main thread. |
| `Sources/MacViews/Sidebar` | Part of `ImageFlowMacViews`: `ThumbnailSidebar`, which hosts `ImageFlowUI`'s [`SidebarView`](documents-and-window.md#the-list-of-sheets) and gives it the keys and the menus of AppKit, and `PanelMenu` (`NSMenu` mode builders). |
| `Sources/MacViews/Inspector` | Part of `ImageFlowMacViews`: macOS AppKit host and specialised controls for the Inspector: `InspectorPane` (hosts `ImageFlowUI`'s `InspectorView`) and `EditBarView` (hosts `ImageFlowUI`'s `EditBarContentView`). |
| `Sources/Protocol` | `ImageFlowPageChannel`: `PageChannel`, the app's end of the channel to the editor page, with the Swift types generated from `src/page-protocol.ts`, and where the sheets are on the page (`SheetPlaces`). |
| `Sources/PhotosFake` | A fake Photos library for tests and checks: `ImageFlowPhotosFake` for the package's tests, and compiled into the app itself, which leaves it out of a release. |
| `Sources/UIChecks` | What the checks and tests read and press in the settings, the asset filter and the questions of `ImageFlowUI`, by the texts that are shown: `ImageFlowUIChecks` for the package's tests, and compiled into the app itself, which leaves it out of a release. |
| `Sources/Photos` | `ImageFlowPhotosLibrary`: the Photos library as the app needs it (`PhotosLibraryPort`), through PhotoKit, and drags out of the Photos app (`PhotosDrop`). Compiles for iPadOS too: it is one of the portable modules that `node mac/check-ios.mjs` builds. |
| `Sources/App` | `BookWindowController` is the window of a book: it makes and owns the parts named here and goes between them. What the window shows of the book is in `ImageFlowUI`'s `BookWorkspace` (the sheets, and for each its preview and whether that is out of date; what is requested, live and selected; the modes of the panels), and every part reads it there. `WorkspaceShell` is the window's AppKit frame: two `NSSplitViewController`s (the sidebar at full height; canvas and Inspector above `StatusBarView`) and the `NSToolbar`, with `PanelPreferences`, file drops and live split-resize hooks; `AssetStripController` has the place of the asset strip below the canvas; what the toolbar and the status bar show is `BookChromeState`, which follows its owners ([The bars of the window](documents-and-window.md#the-bars-of-the-window)); `SidebarController` turns sidebar actions into book edits; `BookEditing+Mac.swift` supplies the Mac compiler, caches and Lightroom hooks for `ImageFlowOpenBook`'s `BookEditing`; `UndoRouting.swift` shares one Undo/Redo target resolver across menus, toolbar and commands. Parts of the window's work have classes of their own: `EditorBridge` hands the live editor from sheet to sheet, puts its view on the canvas and does what its page asks of a window, `BookJobs` asks for the exports and checks of the book and tells how they ended, `CanvasController` says how the canvas shows it, and `AssetOperationsController` does what the asset strip and its menus ask for. `SheetHost` asks a question in a SwiftUI sheet and answers once; `HostedWindow.swift` sets up the windows that hold one SwiftUI view. |
| `Sources/Editor` | `EditorEngine`, which the app asks for its browsers, `CEF`, Chromium, like the Electron app's artwork and print path, and `WebKit`, which shows books with the system's engine when the user turns it on (see [Books shown with WebKit](pages-and-editor.md#books-shown-with-webkit)). |
| `Sources/WebPages` | `ImageFlowWebPages`: the pages of a book in WebKit, for the Mac and an iPad: `WebHiddenPages`, `WebEditorPage`, `WebWall` (what they reach), and the Mac's `WebSheetView`. |
| `Sources/LiveEditor` | `ImageFlowLiveEditor`: the live sheet without its view, its window and AppKit, for the Mac and an iPad: `LivePage` (what the page tells and is asked for, and how what is open in it ends), `SheetCapture` (the picture of a sheet that leaves), and `PreviewPipeline` with `PreviewPass` and `PreviewFiles` (the pictures of the sheets that are not live: the previews of the canvas and the sidebar, one pass at a time, and the tiles of the layout picker). The window is their `LivePageHost`, the engine gives an `EditorPageView` and a `PreviewRenderer`. |
| `Sources/OpenBook` | `ImageFlowOpenBook`: the logic of an open book, without its window and without AppKit: `BookEditing` (queueing edits, undo history, texts, sources and copies), `BookPlacement` (validated spread placement planning and commit), `BookChecks` and `BookExports` (its Book check and its exports, one of each for all windows; `CheckOrder` says when a check is due), `SwiftPages` (the pages it answers, its check and its print), `TemplatePages`, `BookSites`, `LocalDrawings`, `DocumentPictures`, `TemplateSync`, `BookDrafts` ([the unsaved texts](pages-and-editor.md#text-that-is-being-typed)), `TileClock` and `LaunchClock`, with the hidden pages (`HiddenPageHost`), what one may do and load (`HiddenPageRules`), what draws previews in them (`PreviewRenderer`, `HiddenPagePreviewRenderer`) and `PreviewCache`, which keeps previews between launches. Compiles for iPadOS (`node mac/check-ios.mjs`). |
| `Sources/Panels` | `ImageFlowPanels`: what the panels and the asset strip of one window show, read from the open book without AppKit, for the Mac and an iPad: `SwiftPanels`, `PanelReader` ([when each is read again](documents-and-window.md#what-is-read-again)) and `StripAssets`. |
| `Sources/AppSupport` | `ImageFlowAppSupport`: `NavigationRule`, where the embedded browsers may navigate, and the window's rules without AppKit: `DocumentCoordinator` (the sheet that the editor holds, by its ID, and what the page was asked; which sheet is selected only the `BookWorkspace` of the window says), and `SheetNames`. Also what books as documents need besides AppKit: one opening per folder, the questions on closing and quitting, which commands are offered (see [Books as documents](documents-and-window.md#books-as-documents)). |
| `web` | The page of the [live sheet](pages-and-editor.md#the-live-sheet) (`editor.tsx`, `sheet/`), the presentation (`presentation.tsx`), the page that draws sheets (`render.ts`), what the first two have (`page-base.ts`: the page's end of the channel to the app). `web/build.mjs` [builds them](pages-and-editor.md#the-built-pages), and a script phase of the Xcode project puts all into `Contents/Resources` (`bundle.sh pages`). |
| `checks` | What drives the built app: see [Checks](../../../mac/README.md#checks). |
| `Sources/Concurrency` | `ImageFlowConcurrency`: an answer that is waited for at most so long (`FirstAnswer`), a wait for the next change of a state (`StateChanges`), work done one after the other (`OneByOne`, `Turns`), blocking work away from the tasks (`offMain`), and a continuation that several callbacks may try (`Once`); see [Threads](#threads). |
| `Sources/Book` | `ImageFlowBook`: the book store in Swift (see [The book store](book-store.md#the-book-store)), and `SwiftBookRules`, the document core as the `BookRules` that the store asks. |
| `Sources/Locations` | `ImageFlowLocations`: `FileBookmark`, the only caller of the bookmark and security-scope functions, `SourceLocations`, the only code that knows where a linked file is (see [Where linked files are](pictures.md#where-linked-files-are)), and `FolderChanges`, the only caller of FSEvents. |
| `Sources/LegacyImport` | `ImageFlowLegacyImport`: all that reads what the Electron app left on a Mac, and the record of what was imported of it (see [What the Electron app left](book-store.md#what-the-electron-app-left)). The store asks it through `FormerApp`, and nothing else names that app's data. |
| `Sources/BookCore` | `ImageFlowBookCore`: the document rules in Swift (see [The document core](document-core.md#the-document-core)). |
| `Sources/TemplateBundles` | `ImageFlowTemplateBundles`: the files of a template, its compiled bundle and the cache of these, and the interfaces of whoever compiles and checks one. Portable. |
| `Sources/TemplateCompiler` | `ImageFlowTemplateCompiler`, for the Mac only: a book's template to the bundle its pages run, its types and its packages, without Node (see [Compiling templates in Swift](template-code.md#compiling-templates-in-swift)). |
| `Sources/BookPages` | `ImageFlowBookPages`: `BookTemplate`, the compiled template of one open book (see [Compiling templates in Swift](template-code.md#compiling-templates-in-swift)), what the pages of the book load, answered by the app, and the finishing of a printed PDF (see [Pages of an open book](pages-and-editor.md#pages-of-an-open-book)). |
| `Sources/BookCheck` | `ImageFlowBookCheck`: what is said of what pages found: the report and the rows of the Book check, the question and the notice of an export, and the findings that agents are told (see [The automatic Book check](documents-and-window.md#the-automatic-book-check)). |
| `Sources/Editing` | `ImageFlowEditing`: `EditQueue`, through which every edit of an open book goes (see [The edit queue](document-core.md#the-edit-queue)). |
| `Sources/Sync` | `ImageFlowSync`: the storage that books sync through and the engine that syncs an open book, in Swift (see [The sync storage](sync.md#the-sync-storage) and [The sync engine](sync.md#the-sync-engine)). |
| `Sources/Sync/CloudKit` | `ImageFlowSyncCloudKit`: the store of iCloud, and `SyncConnection`, the one place that chooses it. The settings (`ImageFlowSettings`), their views and the agents' tools are without CloudKit. |
| `Sources/SyncSchedule` | `ImageFlowSyncSchedule`: when books sync, what the user can do about it, and how it stands, without any UI (see [When books sync](sync.md#when-books-sync)). |
| `Sources/Settings` | `ImageFlowSettings`: what the user has chosen, each choice by name and where it is kept (`NativeSettings`, [0021](../../decisions/0021-what-is-kept-where.md)). It depends on no other module. |
| `Sources/SyncSetup` | `ImageFlowSyncSetup`: how a status is said, in the status bar and the menu (see [Sync in the app](sync.md#sync-in-the-app)). |
| `Sources/Agents` | `ImageFlowAgents`: the tools agents may call, and which arguments they take (see [The agent contract](agents.md#the-agent-contract)). |
| `Sources/AgentTools` | `ImageFlowAgentTools`: what the tools do with an open book, without its window (see [Agent access](agents.md#agent-access)). |
| `Sources/AgentLink` | `ImageFlowAgentLink`: the connection between the app and its helper for agents (see [Agent access](agents.md#agent-access)). |
| `AgentHelper` | `Contents/Helpers/imageflow-mcp`, the program that agents start, a package of its own with the MCP Swift SDK (see [Agent access](agents.md#agent-access)). |
| `Tests` | Swift unit tests of the canvas, caches, navigation rule, book store, documents, edit queue, document core and the open book (`swift test --package-path mac`). |

## Threads

What more than one thread uses is an actor, belongs to the main actor, or is in a `Mutex` that holds it, so that the compiler sees that nobody gets at it otherwise. `@unchecked Sendable` is for what the
compiler cannot know: a type of the system that does not say what it is safe for, or a bare pointer. A line above it says which of these it is. What is called back on a dispatch queue (`AgentListener`,
`LightroomListener`) is an actor that runs on that queue. A `Mutex(())` guards what is not memory, such as a file that is read and then written, or a folder in which a name is taken.

Work that blocks its thread (files, decoding a picture, another program) goes through `offMain` and not `Task.detached`: Swift's own threads are as many as the processor has cores, and a few slow disks would
hold up every task of the app. `Task.detached` is for what only computes, or only awaits. Finding the one path that a folder has whichever way it is written asks the disk, too: it is done once, where
the folder comes in, and the path is kept beside it (`SyncedBookRow.resolved`, `RecentBooks`). An `async` function that is there to compute away from the main thread says so with `@concurrent`; `nonisolated`
alone says only that it does not need the main actor.

A task that waits until something is so looks at it in a loop, and waits in between for the next change with `StateChanges`: not with a list of continuations of its own, nor by looking every few
milliseconds. `wait(within:until:)` is that loop with an end. One that is cancelled stops waiting at once with a `CancellationError`. What has to go on all the same does not wait this way, and says why: an edit that was made waits until the book takes it
(`BookSession.takesEdits`), and what follows typed text waits until that is in the book (`BookEditing.whenDone`). What changes in a folder is such a wait, too: `FolderChanges.stream` is an `AsyncStream` over FSEvents,
which ends with the task that goes through it.

A pause is right where nobody tells of a change, or where the time itself is meant, and says so where it is: files on volumes that tell of nothing are looked at every 10 s (`BookFileSources`), a linked text that another program writes every 5 s (`TextEditorWindow`), a template whose files are
just being saved or whose page failed is tried again after a moment, and what follows a drag, a scroll or typing waits until that pauses.

`FirstAnswer` gives up waiting for a question after a time, or when whoever asks is cancelled, but the work it waited for may go on. What has to wait for the end of the work it cancels (`ClosedBooks`), to end a
process (`ProgramRun`), or to tell the other side (`AgentLink`) does so itself. `OneByOne` runs each piece whatever became of the one before; the edits of a book have a queue of their own (`EditQueue`), which
takes them from any thread.

The blocks that the app hands to CEF say in their headers where they are called: `NS_SWIFT_UI_ACTOR` for the main thread, `NS_SWIFT_SENDABLE` for any other.
