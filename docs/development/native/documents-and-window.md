# Documents and the window

Books as documents of the app, the template library, and the window of a book. Part of [How the native app works](index.md). Paths such as `Sources/Book` and `web` are below `mac/`.

## Books as documents

`node mac/run.mjs` runs the app with an `NSDocument` for each book (`Sources/App/BookDocument*.swift`) in front of a
`BookSession` of [the book store](book-store.md#the-book-store). The window shows the session's book and edits it
(see [Editing in the window](#editing-in-the-window)), and the app answers its pages (ADR 0018). Started without any argument, as by the Finder, the app keeps its state in ImageFlow's
folder in Application Support.

```sh
node mac/run.mjs [--as-app] [--book PATH]   # a copy, of the starter or of PATH; its state goes with it
node mac/run.mjs --edit PATH [--state DIR]  # PATH itself
```

The app opens each `--book PATH` where it is; copying is the caller's matter. What it keeps outside a book (approvals, the history of saves, the record of a save that is
under way; not unsaved edits, which are only in memory until they are saved) is in one folder per book:

- in `books` of the user's `Application Support/ImageFlow`, or of `--user-data DIR` instead of that. What 1.0 keeps of the book there is taken over at the first opening, and a book that 1.0
  or another run has open is refused. The other way round 1.0 does not see that this app has a book open. `--state DIR` names another folder than `books`, for tests;
- in `state` of `--copies DIR`, for the books in that folder: disposable copies, for which nothing of 1.0 is looked at.

AppKit never opens, saves, copies or reverts a book, and does not decide about quitting. What it calls goes to the session (the table under
[Under an `NSDocument`](book-store.md#under-an-nsdocument)); what it tries otherwise is refused and noted (`AppKitRefusals`), and the check wants no notes.

- **Opening and restoration.** `BookDocumentController` opens a folder once: a second request for it, by any path, joins the first. Requests from before the app is ready, while
  it quits or while the book is closing wait. In normal user runs, open book windows save their book URL, a bookmark (so books renamed while closed still reopen, unless moved to the Trash), and selected sheet; macOS window restoration (`restoreWindow` / `reopenDocument`) reopens them through `BookDocumentController`'s `BookSession` path (never `NSDocument`'s `super`) without prematurely centering or presenting the window before AppKit restores its frame and state. Missing, trashed, or unreadable books are skipped without an alert, and Welcome appears only if no book opened. Separate `--user-data` profiles and trial runs (`--copies`, `--settings`, `--state`, iCloud test builds, and automated checks) keep restoration off.
- **Closing.** A book that cannot be saved asks in a sheet: Try Again, Save a Copy…, Don’t Save, Cancel. After a copy, an edit that is not in it is asked about again.
- **Quitting** closes all books and asks about each that cannot be saved. A Cancel loses nothing, since what is given up is dropped after the last question; books that were closed by then stay closed. `applicationShouldTerminate`
  answers later, and AppKit waits in a run loop that does not run the main queue if `terminate` was called from it: code quits with
  `DocumentAppDelegate.requestQuit()`. While a sheet is up, AppKit refuses to quit.
- **Off** in the menus: AppKit's own Duplicate and Revert To Saved (the app has [commands of its own](#duplicate-revert-and-the-title)), Save As, Lock, Browse Versions, Move to iCloud, Page Setup, Export as PDF, Share. **Print…** is the window's, which prints [a proof](pictures.md#print-and-export); the document still refuses AppKit's own way to it, by which a script would print without the questions, and the Finder’s Print does nothing. Rename and Move To work.
- **The type.** A release exports `ch.wirhabenzeit.imageflow.book` and is its Owner (`mac/Info.plist`, `mac/Config/Release.xcconfig`). A build of a checkout only imports the type, with rank Alternate: as an owner it could become what the Finder opens books with.
- **Undo** in the menu is the book's, except while text is typed, in a native field or in the page: then it is only about that text.
- **A book that cannot be saved** (a failed save, a conflict, a missing folder) says so in the status bar, in red and in front of everything else, until it can be saved again; the whole text is in the tooltip.
- **Not there yet:** Ctrl-C as a quit.

`build.sh` leaves the modules to Xcode, which compiles each only when it changed (`.build/xcode`). An unchanged build takes some 3 seconds and runs no script: each script phase lists what it read ([Xcode](../../../mac/README.md#xcode)).

### Starting a book

- **New Book…** (⌘N, `NewBookWindow`, `NewBookContentView`) shows the templates of the library with a picture of each, and whether the book starts with the template's opening spreads or empty. Then the save panel asks for the name, which is also the title.
  `NewBookDocuments` (`Sources/Library/`) decides what is in it; `NewBook` (`Sources/Book/`) writes it beside its place and moves it there, so a book is whole or not there. It then opens as any other.
- **The built-in templates** are in `Contents/Resources/starters`, with their names in `starters.json`; a script phase of the Xcode project puts them there (`bundle.sh starters`). A new book gets the declarations for those who edit its template from `AuthoringSDK`, as after a rebuild of its packages.
- **Welcome** (⇧⌘1, `WelcomeWindow`, `WelcomeContentView`) comes at launch if no book opens, with a click on the Dock icon while no window is open, and after a book that failed to open. It goes when a book's window comes up. `WelcomeBook.list` makes one list of the books
  that were opened on this Mac and those that [sync](sync.md#sync-in-the-app); a book is one row, whichever list has it. Rename changes the title in the book: one that is not open is opened for it without a window, saved and closed (`BookDocumentController.retitle`).
- **The recent books** (`RecentBooks`, also for File → Open Recent) are `recents.json` beside the app's settings, at most 20, with a picture of each cover in `Recent Covers`. A book that was moved is found by its bookmark. The first start takes over
  the Electron app's `recent-documents.json`, which is only read (`LegacyImport`). The system's list of recent documents, for the Dock's menu, is made from it (`SystemRecents`, [0021](../../decisions/0021-what-is-kept-where.md)), only by an app with the user's own settings that is not in a check: copies in temporary folders are no use there.

### The template library

**Window → Templates** (`TemplatesWindow`, `TemplatesContentView`) lists, searches, imports, exports and removes templates, and starts a book from one. `TemplateLibrary` (`Sources/Library/`, tested without the app) is the Electron app's library: `Templates` beside the settings, with a folder and
a `library.json` for each template, and `template-trust.json` for the sites that are allowed. Either app reads what the other has written, and an `.imageflow-template` file is the same.

- **Importing** takes a folder or an `.imageflow-template` file, from the panel, dropped on the window or opened in the Finder. The files are copied first and judged there, and the template is loaded once in a hidden page without network, to hear what it declares. The
  question names its packages and sites. One with the same ID is moved aside before the new one takes its place, and then goes to the Trash; if the app ends in between, it is back or gone once the library is looked at again, and if it cannot be moved to the Trash,
  it is kept and nothing is imported. `travel` replaces `Travel` where the volume takes both for one name, and the user is asked then, too; the Electron app compares the IDs alone.
- `TemplateArchive` reads and writes the file without any other program. It refuses paths that leave the folder, links, and archives that are too large.
- **Removing** moves the folder to the Trash; in a check, to `Trash` beside its settings. A built-in template that an imported one had replaced is there again.
- **Pictures.** A template without a `preview` of its own is drawn: its first opening spread, in a hidden page. One whose sites the user has not allowed is not drawn, and has no picture. Which sites it may reach is of its hash,
  so it is drawn from the very files with that hash, or not at all if the library has others by then.
- **Not here:** pickers that a template brings of itself.

### Sync of the template library

The templates that were imported are the same on all Macs that sync their books through one storage (`Sources/Library/LibraryPass.swift`, `LibrarySync.swift`, without AppKit). The records are those of the Electron app: `templates/operations/<id>/<revision>-<uuid>.json` says that a
template is there, with its hash and its archive, or that it was removed, and `templates/archives/<sha256>` has the files. What this Mac and each storage last had in common is in `template-library-sync.json` beside the settings, which either app reads.

- **A pass** (`LibraryPass`) first sends what has changed here since then, then takes in what holds in the storage. Of two records the one with the higher revision holds, of two with the same the one stored later, then the greater ID: every Mac sees the same one win.
- **Stored later is not made later.** A Mac that has not seen the latest record compares the versions first, which the templates themselves say. If the storage has the higher one, that is taken. If this Mac changed the template since they last had it in common, its version is sent,
  also with an equal number, as in Electron. If they never had one in common (the first sync), the user chooses in the Templates window: **Keep This Mac’s** or **Use the Other**. Until then neither is touched, and the other templates sync. That is also asked for equal versions with different files.
  Electron sends in all these cases, and an old copy could replace a newer template on every Mac.
- **A removal is only of what was seen.** If another Mac has changed a template since, it comes back here, and is not removed there.
- **What is replaced here** goes to the Trash, called by its name and version (Electron's `.replaced-…` is hidden there; so it was for imports). The Templates window names each template that another Mac's version replaced, until the user clicks OK. Records and archives stay in the storage, as in Electron.
- **Nothing is deleted.** A template that was replaced or removed elsewhere goes to the Trash. If the Trash does not take it, it stays and the pass says so; Electron deletes it then.
- **What is only missing is no removal.** A library folder that is gone, files that cannot be read, an import that was cut off: none of these takes a template away from another Mac. Only a template that is gone from a library that is there does.
- **Cut off anywhere**, the next pass goes on. An archive is stored before the record that names it; a template is in its place before it is noted; the notes are saved after each one. The ID of a record is made of what it says, so a record whose answer was lost is stored again as the same,
  with the time it had. With a new one it would win over a change that another Mac made in between.
- **A template of another Mac is not trusted here.** It is checked as an import is, without asking and without allowing its sites: a grant is for one hash on one Mac ([ADR 0006](../../decisions/0006-template-capabilities.md)). One that this app cannot load, or whose archive is damaged, is left out and named, and the others go on.
- **Another storage or account.** Nothing is sent or changed until the user chooses **Sync Templates Here**, in the Templates window or in Settings → Sync. The first pass then merges both: what was noted of that storage before is forgotten, so no removal is sent, and an old removal there does not
  take a template of this Mac, which is stored again after it. The wish is noted before anything is sent, so a pass that was cut off does not count for the next account. A storage that the user has just chosen in Settings is taken without that question.
- **IDs that differ only in upper and lower case** have one place in most libraries and sync folders. One that has nothing to do with the other is not sent, and the Templates window names both. If an import has put `Travel` in the place of `travel`, that is stored as a change of `travel`, and no removal. ImageFlow 1.x reads that
  record and keeps its own version, as it wants the same spelling. Records that 1.x has stored in the folder of the other ID are passed over.
- **Records of a newer format** stop the sync of the library until the app is updated.

`LibrarySync` decides when: when the app starts, comes to the front (not within 5 s), wakes or is online again, half a second after the library changed, when the storage says that it changed, with Sync Now of a book, and otherwise every minute (all numbers but the half second are of [`SyncTiming`](sync.md#when-books-sync)). After a failure it waits longer each time, up to 15 min.
A full storage gets nothing more for a while, or until the library changes; what others have sent still arrives. A pass that finds nothing new reads one file and one list, and writes nothing. With **Sync automatically** off only Sync Now, Sync Templates Here and the button in Settings start one.

Other differences from Electron: a record that the storage has lost is stored again at its revision, not one higher, so it does not win over a change that another Mac made after it and that arrives late. A template with the files of a built-in one is taken in like any other.

`TemplateSync` (`Sources/OpenBook/`) joins it to the storage of the books; the Templates window and Settings → Sync show `LibrarySyncStatus`. `LibraryPassTests` has two Macs over one storage, one that is cut off, and records as Electron 1.x wrote them; `LibrarySyncTests` has the times. `node mac/checks/icloud.mjs` has the two Macs over the real iCloud.

### Duplicate, Revert and the title

These are commands of the app (`BookDocument+Commands.swift`), not AppKit's, which would copy or replace the folder behind the session's back.

- **Duplicate…** (⇧⌘S) copies the book as it is shown, with what is not saved yet, and opens the copy. “Include all files” is there if the book links files or has photos from Photos or Lightroom. `OpenBookPictures.collect` then gets every original, all or none, and
  `DuplicatedBook` writes into the copy's manifests where they are; the user's permission for the files elsewhere does not go along. The copy is written whole or not at all.
- **Revert To → Last Opened** asks, and can be undone. **Version on Disk** is there while something is not saved, and lets go of it, which Undo brings back, too. They stand where AppKit puts *Revert To*, below Move To, as a Mac user looks for them there. There is no Browse All Versions: the versions of `NSDocument`
  would copy the whole folder behind the store ([ADR 0018](../../decisions/0018-native-app-swift-session.md)).
- **Another program's change beside unsaved edits** asks which version to keep; Decide Later leaves both, and nothing is saved until then. Version on Disk asks again. If it is changed once more before the user has answered,
  they are asked about that version, too (`BookSession.settleOutsideChange`). If what is on the disk cannot be read, it is asked about after 3 s, as another program may still be writing.
- **The title** is the book's own (`set_title`), and what its window is called; a book without one goes by its file's name, which the title does not change. It is changed in the sidebar, where the file's name is offered, too.
- **A book that cannot be written** opens for reading only. It says so under its title, its spreads are shown as their previews and take no edits, and it can be exported and duplicated. Its template’s packages are not rebuilt.
- **Quitting and closing** ask first if a book is being exported, and quitting also while originals are still being uploaded or a book is downloading.

### Editing in the window

| | |
| --- | --- |
| `BookEditing` | One per document: takes the edits of the controls and the page to the [edit queue](document-core.md#the-edit-queue), tells the pages and the windows [what happens to the book](#state-events-and-actions), and is the document's Undo history. [Several windows](#several-windows-of-one-book) may observe it. |
| `SwiftPanels` | What the window asks for the panels: the sheets with the facts of the book (`ShownSheets`), layouts and Inspector by spread and page, and the settings of the whole book, which need no sheet (`bookSettings`). The [sidebar](#the-sidebar), the [layout picker and the Inspector](#the-layout-picker-and-the-inspector) come from the book itself; what the template calls a sheet from the page; the drawings of the layout tiles from `LocalDrawings`. |
| `PanelReader` | One per window: asks `SwiftPanels` for each panel that is [out of date](#what-is-read-again), and shows the answer if the selection is still the same. |
| `BookChecks` | One per document: [when the book is checked](#the-automatic-book-check), the check that runs, and what the last one said. |
| `BookExports` | One per document: the export or proof that runs, from the preparation to the saved PDF, and how far it is. |
| `BookSettingEdits` | One per window: the edits of the book's parameters and format, one after another, refused if [somebody else](#edits-from-the-native-controls) has changed the same setting. |
| `StripAssets` | One per window: the assets as they were read last (`latest`), for the [asset strip](pictures.md#the-asset-strip), Manage Assets and the Inspector. |
| `LocalDrawings` | Has the sheets and layout tiles drawn, and decides which are drawn again: those that draw something else of the book, its pictures, its texts or its template than before. |
| `SwiftPages` | [Answers the pages](pages-and-editor.md#pages-of-an-open-book) of the book, makes its check and its copy for print. |
| `BookSites` | Decides [which sites the template reaches](template-code.md#sites-a-template-may-reach), asks the user and keeps the answer. |
| `TemplatePages` | Reads [what the template declares](template-code.md#the-template-of-an-open-book) in a hidden page, for the rules, and says what is wrong with it. |

An edit does not take the live sheet out of the editor and open it again. The page changes in place, and the previews of the changed sheets are drawn again once the edits pause for 0.3 s.

#### State, events and actions

What an open book tells its windows comes in three kinds (`Sources/OpenBook/BookEvents.swift`), and a new message belongs to one of them:

- **State** lasts, and only the newest counts: it is observable, and has a value for a window that comes later. `BookEditing.status` has the number of the book's last change, the Undo history and what the template calls the sheets. SwiftUI reads it; AppKit follows it with a `Follower`.
- **Events** (`BookEditing.Event`) happen once and are told in order, to every observer there is at that moment: an edit is about to be made, the book changed, it is drawn, an edit was refused, a notice, another template. A refusal or a notice [may be for one window only](#several-windows-of-one-book). Nobody hears those of before.
- **Actions** are asked of a window and answered (`BookParticipant`): enter what is open in the page or in a text, say what the user is at, ask before a book is converted. An edit waits for the answer.

What a page says of itself, as its marks, stays between the live page and the window's panels (`EditorBridge.makeLivePage`).

#### What is read again

`BookWorkspace.outdated` is the set of panels that no longer show what is. Each cause adds its own there: another sheet or page (the workspace itself, with `selecting`), a change of the book (`BookWorkspace.refreshScope`), news of the template or the page (`PanelReader`). `PanelReader` follows the set and reads each panel once,
however many causes came together, and nobody calls for it. After an edit the list of sheets is read in every window; the layout picker and the Inspector only where the edit touches the selected sheet or the whole book; the Book settings only when it touches the whole book.

The assets are read again 0.3 s after something of them changed (`StripAssets.outdate`; 1 s while previews arrive), one reading at a time: after an edit that may change which sources there are or where they are used (`BookDifference.concernsSources`), not after a parameter that names no source, nor after a crop; and after news of the pictures.

- **Before ⌘S, closing, quitting, an export and a check that the user asks for** the window takes what is being typed (`settle()`): it ends the typing in a native field, enters at once what a control
  still holds back (a colour waits for a pause; `InspectorController.enterPending()`), waits for the answers to the edits of its own controls,
  and then always asks the page to finish, which ends an open crop or text and tells the edits that still wait there. If one is refused or cannot be entered, that step stops and says why; ⌘S then
  answers its completion handler with `NSUserCancelledError`, so that nobody takes the book for saved and no second alert comes up (`SavingBook`). A page that has told
  of no editor and no waiting edit (`editing`, `editBar`, `pending`) gets 3 s to answer, and is then not waited for. Before an edit of a native control only a page that has told of something is asked.
- **An export, and a check that the user asks for,** is of the book with all that is typed for it, in every window of the book and in those of its texts (`BookEditing.prepareForJob()`), and takes the book as it is then. The document has its windows and texts enter what they hold (`settleWindows`); if something was typed in one of them meanwhile, that is done again, three times at most, and then the job says that the book is still being edited. Once an export is cancelled, or the window that asked for it is gone, nothing more is entered or saved for it and no field loses the keys, also if it still waits for the sync or behind another job (`settle(before:)`); what is just going into the book gets there. A text that cannot be saved,
  or has another version outside, ends the job before it has begun: it names the text, whose window has the choice, and writes over neither version. That choice has to be made even when what was typed is taken back. Linked texts are read again
  first, as the system tells of a file only a moment after it was written; one that is there and cannot be taken, as it cannot be read, is too large or macOS denies it, ends the job too, while for one that is away the book’s own copy is used, as ever. An edit during an export stops it, with the reason. A check that nobody asked for enters nothing ([The automatic Book check](#the-automatic-book-check)).
- **Every edit of the book goes this way**, imports and relinking too. Which text a box holds is an edit like any other.
  The contents of a Markdown text (a file under `texts/`) have an edit of their own (`EditRequest.Edit.text`, `BookEditing.write`), as there is no command for them: one step of Undo, saved with the
  rest, and drawn again where it shows. `TextEditorWindow` sends it for texts inside the book; a linked text is outside the folder and is written to its original after the user chooses to edit it there, or copied into the book first.
- **Spreads that come and go.** `EditQueue.newSpread(behind:)` works out what Add Spread adds, as the Electron editor does (`BookCore/Commands/NewSpread.swift`). The new spread or copy is selected, after a deletion the
  one that takes its place, and Undo and Redo select what they bring back (`SheetSelection`). What is still being typed in the Inspector is entered before the spread is duplicated, swapped or deleted.
- **What a layout set aside** is listed in the Inspector (`InspectorKept`, `KeptContents`), in the sections "Set aside" and "Replaced" as in Electron. The list comes from the book (`EditQueue.keptContent`), not from the
  page. *Place in…* sends `place_kept` and is refused if the box no longer holds what the menu said (`.applyIf`), so a box filled meanwhile is not overwritten; *Discard* sends `discard_kept`, which names the photo or text
  and is refused once that is gone (`.apply`). Not there: dragging an item of the list onto the page, and the line that names element settings kept for other layouts.
- **A book without spreads.** The last spread can be deleted, as in the Electron editor. The window then shows `EmptyBookView`, in the middle or below the cover: the template's opening spreads as one step, or
  one of the layouts that can start a book (`EditQueue.firstSpreads`; New Spread takes the first). The page shows no such choice of its own here, and no sheet is open in it until there is one. The content export is off meanwhile.
- **A book that moved** is served from its new place, and the open sheet loads again.

### The sidebar

The rows, their labels, what may be done to each, the choices of *Change Layout*, the format, the cover and the counts come from the newest book (`EditQueue.sheets()`: `LiveBook.sheetList` and
`LiveBook.facts`) as soon as an edit is in it. With a template that cannot be read the sidebar shows what the book and the last valid declarations give.

- **Drawings come later, by spread.** A sheet that is new shows a placeholder until it is drawn, one that is gone goes at once, one that moved takes its picture along, and one that did not change keeps it.
  A sheet that the pages do not know yet can be selected; it opens once they have the book (`DocumentCoordinator.undrawn`).
- **Names.** What a template calls a sheet by its `title` function is known only to a page that runs the template. The editor's page is one: the frame of the live sheet works out the names of all sheets with every book it is given
  (`applySheet` in `src/render.tsx`, `pageTitles`), whoever made the edit, and sends them on before it draws. The page tells the app (event `names` of `src/page-protocol.ts`) with the revision of the book they are of. `SheetNames`
  (tested without the app) takes only those of the very book that is listed. It keeps the last name of a sheet as long as its layout is the same, also when its text changes, and otherwise shows the label of the layout until the page has named it.
  - It costs no page and no evaluation of its own, and nothing while a text is typed: that is no edit until it is entered. Of edits in quick succession the frame leaves out those that a newer one has overtaken.
  - A sheet whose `title` throws keeps the name it had; the others get theirs. The page itself then shows the error of the template, as in Electron. One that never returns holds up the frame, and with it all names.
  - A copy or a new sheet is named like the others, by what it holds itself and where it is: until its own page is there, the sheet that was open before stays in the page, and its frame names the whole book, also after Undo.
    Only when the page has to load another frame do the names wait for it: when the open sheet itself is deleted (also by Undo, once a copy is open), or when the book comes whole, as with a new picture
    or template. Until then the sheets keep the names they had.
- **A sheet that is gone while it opens** (Duplicate and at once Undo) is given up by the page (`gone`), and the one that is then selected opens (`DocumentCoordinator.openOvertaken`).

- **Issue dots.** A sheet on which the Book check found an error or a warning has a dot by its pages, in the list and above the sheet on the canvas, and Check This Spread in its menu.
- **What VoiceOver has of the canvas** is a button for each sheet, which is that of its spread or the cover (`SheetDocumentView.show(_:ids:)`): in another order or beside new sheets it says and selects the same one, and once its sheet is gone it does nothing.
- **Several spreads** are selected with ⌘-click, ⇧-click, ⇧-arrows and ⌘A, and deleted, duplicated or moved together, each as one step of Undo. The cover is selected alone, and the sheet on show is one of the selection. A sheet chosen on the canvas (a click, its menu, an arrow key) is selected alone, so a command there never takes spreads that only the list shows as selected; the menus say how many they mean.
  What a selection can do is worked out from the book (`SheetList.selections`). A move is the command `move_spreads`, which checks the whole new order at once.

#### The list of sheets

The whole sidebar is SwiftUI, in `ImageFlowUI`: `SidebarView` has the header, the Book settings and `SheetListView`. `SidebarModel` says what can be done with the sheets, and tells the window. `SheetListModel` has the
selection, what is in sight and the drag; `SheetListLayout` works out where every sheet is from the shapes of the sheets and the width, so only the tiles in sight are made (with VoiceOver, all).
It was [compared with the system's `List`](list-comparison.md) on a book of 300 sheets. What takes a drag is also an action for VoiceOver (`SheetListModel.Action`).

- **The drag** is one `DragGesture` on all the sheets, not on a tile: a tile that scrolls away is gone, and its drag with it. It is no drag of the system, as nothing outside the list takes a sheet. On an iPad it
  begins with a long press, since a finger that moves at once scrolls; that compiles, but no app uses it yet.
- **The picture under the pointer** stays whole within the list, whose pane would cut it off, and pales outside, where letting go does nothing.
- **Never scroll within an update of the views** (`onChange`, also that of a `TimelineView`): SwiftUI then writes the new position and the one before into the `ScrollPosition` in turns, for ever, and the app hangs.
  `SheetListView.later` waits until the update is over.
- **Another width** is told to the model before AppKit lays the sidebar out (`ThumbnailSidebar.setFrameSize`), so the tiles and the scroll follow the divider in the same frame.
- **AppKit** keeps two things: the keys, by the first responder, which the menus ask for; and the menu of a sheet, which the canvas has too.

### The canvas

`SheetDocumentView` draws the sheets and what stands above them; `CanvasController` says what, and holds the choices of the View menu.

- **Captions**: the pages and the name of each sheet, the issue dot, and for the selected one how its pages are laid out.
- **Guides** (View → Show Guides, off in a new window): bleed, safe area, and on the cover the spine and flaps. The page works them out from the template's format with the geometry the Electron app draws them with
  (`web/sheet/canvasGuides.ts`) and hands them to the app (`canvasInfo`), which draws them over the previews and the live editor alike.
- **Hover** outlines the sheet, page and box under the pointer, but for the selected sheet, which its editor marks itself. The boxes are those kept with each picture.
- **What the edit bar is about** has an outline in the accent colour with a white line beside it, 2 points thick at every zoom, for as long as its editor is open: a box, an element or
  a text. The page says where it is (event `edited`) and draws none itself here; the outline of the sheet and of the page fades meanwhile.
- **Canvas Layout** is one column or a grid of 1–4 (`SheetLayout`, pure); in a grid the up and down arrows go by rows. **Show Cover** hides the cover on the canvas only; choosing it in the list shows it again.
  The layout is the window's, the hidden cover the book's (see [Whose a choice is](#whose-a-choice-is)). A book of only a cover shows it.
- **Space-drag** moves a canvas that is zoomed in, unless text is being typed.

### Whose a choice is

| Whose | What | Where |
| --- | --- | --- |
| The window's | selected sheets, page and photos; the modes of the panels, the widths of the side panes, the height of the asset strip, the layout of the canvas (`BookWindowLayout`) | `BookWorkspace`; macOS keeps the selected sheet and the layout with the window (`BookWindowState`) |
| The next new window's | the layout and the size of the window that was arranged last; which sections of the Inspector are folded | `PanelPreferences`, in the user defaults |
| The book's, on this Mac | whether its cover is hidden | `BookFlag`, by the book's ID, so it stays when the book is renamed or moved |
| Nobody's | Focus Mode, zoom, guides, the photo that is open | gone with the window |

- **Focus Mode** hides the panels and notes the modes from before (`BookWorkspace.modesBeforeFocus`). Those are the window's layout meanwhile, for macOS and for the next window. A panel that is brought back by hand ends it.
- A window that macOS opens again gets its own layout, which does not become that of the next new one.
- The betas of 1.2 kept the height of the asset strip with the book's sorting (`AssetViewOptions.earlierHeight`). A window without a height of its own takes that one; it stays in the book's choices, so a beta still reads it.
- UI checks neither read nor write the user defaults; `PanelPreferences.noted` says what a check would have kept.

### The bars of the window

The toolbar, the status bar and the panels show what `BookChromeState` and their own models have. Nobody asks for them to be drawn again. The owners of the state are observable (`BookChecks`, `BookExports`, `BookJobs`, `DocumentPictures`, `LivePage`, `PreviewPipeline`, `DocumentSync`, `BookWorkspace`), and `BookWindowController.followState` has one `Follower` for each part, which works
it out again when something it read has changed. A new part of a bar gets a follower of its own or reads in SwiftUI. What AppKit does not make observable is told where it happens: the zoom (`showZoom`), Undo and Redo of a text that is being typed (`historyChanged`), a question on the window, a presentation, and the sheets on the canvas (`Follower.again`). A follower only shows: work that has to be done when something begins or ends, such as holding back a synced version, is called there (`BookExports.willBegin`, `onChange`).

A command has one selector and one owner. The menu bar finds the owner through `BookWindowController.supplementalTarget`, the toolbar names it, and its `validateMenuItem` says whether it is offered. Undo and Redo go by `UndoRouting`. Find… goes by `FindRouting`: a text that has a find bar searches itself, a text on the page keeps its keys, and everywhere else in the window of a book ⌘F is the search field of the assets, also from a field of a panel.

What is chosen, on or off is a state of the control, not a symbol or a colour in its label: a `Toggle` or a `Picker` in a menu, `.toggleStyle(.button)` in a bar, and `accessibleToggle` or the trait `.isSelected` for a control that draws its state itself. `ControlStateTests` reads it as VoiceOver gets it (`AccessibilityTree`).
The edge above the asset strip is a splitter for VoiceOver (`PanelEdgeView`): it has a value, and is moved by steps, or by the arrow keys where Tab goes to every control.

**The toolbar is the same for everyone** (`allowsUserCustomization` is off). One of its items is a tracking separator, which stands over the divider of the sidebar, and what is before it belongs to the sidebar. That changes with the mode: in the compact mode the Sidebar button goes before the title, as the rail has no room for it, and the Export button turns into a cross while
an export runs. Customize Toolbar… would let the separator be dragged away or a button past it, and a saved arrangement would then put it over the wrong panel in one of the modes. This was decided from how the toolbar is built; a customizable one was not tried. A toolbar without the separator would give up the sidebar of full height. Nothing is lost by it: every command of the toolbar is in the menu bar too, where System Settings can give it a key.

#### Words, widths and contrast

- **Width.** A bar shows the first of its rows that fits (`ViewThatFits`), and what it leaves out is in its menu: the settings of an element behind *More*, the turns, *Reset Crop* and *Caption…* of a photo in *More photo actions*. `EditBarController` has the state and the commands, `EditBarContentView` the rows.
- **Text.** Text styles, or `@ScaledMetric` where a tile works out its own places. A line of a panel has a least height, not a fixed one. The bars, which have one height, follow larger text as far as `compactTextSize`; what opens from them follows all the way. macOS draws all text styles at one size, so larger text is seen on an iPad only.
- **Increase Contrast.** The system's colours and controls follow by themselves. What draws its own ground takes `quietGround` or `choiceGround`, which give it an edge. The guides keep the colours they have in print and get a white border.
- **`PreviewSample`** has the bars and panels in states that are hard to fit, for Xcode's previews and for `PanelLayoutTests`, which looks for controls that are cut off, covered or without a name. `TEST_RUNNER_IMAGEFLOW_PANEL_PICTURES=<folder>` makes that test write pictures of them. Glass is missing in those.

### Commands about spreads

Every one is a `SpreadCommand` with the IDs of its sheets, never their places: another window, a sync or an agent may order the sheets anew while a menu is open or a drag is under way. A move names the sheet it goes behind.
The menu bar and the keys take the selection of the window (`BookWorkspace.sheets(for:)`), a menu of the list the sheets it was opened for, the page the sheet of its button. All end in
`SidebarController.perform(_:on:)`, which asks `SpreadCommandRules` once more, against the book as it is then: a command for a sheet that is gone, or to a place that is, does nothing but beep and
bring the list up to date. The same rules enable the menu items and the buttons. Undo and Redo are about no sheet, and go by `UndoRouting` to the text that is being typed or to the book.

### Several windows of one book

A document can have more than one window (`BookDocument.makeWindow`; no command opens a second one yet). All of them edit by its one `BookEditing`, and each has a `BookWorkspace`, panels and a live page of its own.

- **Observers.** Whoever shows the book observes `BookEditing` (`observe(as:_:)`: the events, and as whom it is asked), and its drawings, pictures and sites, for as long as it keeps the `ObservationToken` (`Sources/OpenBook/Observers.swift`). A window that closes cancels
  its own; `BookEditing.end` is only for the end of the document. macOS restores the first window alone.
- **The jobs are the book's.** One Book check and one report for all windows, and one export at a time. A window asks for them, and is told how they ended, by its `BookJobs`, which has the save panels, questions and alerts. Every window shows how far they are and can cancel the export; the Dock has each job once, from the document (`BookDocument.showInDock`). What is
  selected, and which problems a panel lists and where it is in them, is each window's own.
- **Before an edit** every window enters what is open in it, one after another. The first that keeps something stops the edit.
- **Whose edit it is** (`BookEditing.origin`): a refusal is told in the window that asked, and only that one goes to the sheet that its edit or its Undo is about. A refusal that belongs to no window is told in all.
- **Closing** one of several windows enters what is typed there. The book is saved, or asked about, with the last one. A check goes on without the window it was asked in; an export ends with it, as nobody would answer its questions, unless the PDF is being saved already.

### The layout picker and the Inspector

Both are worked out in the app (`Sources/Panels/SwiftPanels.swift`, owned by the window alongside `BookWorkspace`) from the newest book and the declarations of its template, with `LiveBook.layoutPicker` and
`LiveBook.inspector` of [the document core](document-core.md#the-document-core). They are [read again](#what-is-read-again) when an edit touches the selected sheet or the whole book, and when another sheet, page or photo is selected.
An answer is shown only if the selection is still the one it was asked for (`BookWorkspace.selectionGeneration`: going to another sheet and back is another selection) and no later one was shown before it. A slider that is dragged shows the
answers in between. A layout is chosen only while the picker shows the sheet and the page that are selected. The settings of the whole book, in the sidebar, are read apart from both (`LiveBook.bookSettings`), also in a book without any sheet.
`InspectorForm` is what the views draw; the settings are held by `SettingsModel` and drawn by `SettingsView` (`Sources/UI/SettingModel.swift`, `SettingViews.swift`).

- **The page says what is marked on it** (event `marks` of `src/page-protocol.ts`), since only a drawn layout knows. The Inspector leaves out the settings that are edited on the page, and lists the marked texts.
  `PageMarkMemory` keeps the answer for each layout. After a switch to a layout that the page has not drawn yet, the old settings stay, disabled, until it has, for 3 s at most.
- **The pictures of the layout tiles** are drawn in a hidden page, a batch at a time. Until they are there the tiles keep
  the pictures they have, also when another sheet is chosen: its choices, their labels and what a click does are there at once, a layout the last sheet had too keeps that sheet's
  picture, and one it had not is an empty card. The new pictures replace them all in one step. Grey tiles with a symbol show only where there was nothing before, or after 2 s without
  new pictures (`LayoutPickerModel.patience`). The key they are kept under (`layoutTileKey`) is made of the book, so Undo finds the old pictures again.
- **A sheet shown as pages** has settings for each. Those of the left page are shown, or of the page with the selected photo.
- **Reset to Template Defaults** is in the context menu of the settings (`reset_parameter`). It leaves what is edited on the page.
- **Apply to Both Pages** is in the context menu of a setting that the other page has too, with the same choices (`InspectorModel.Field.facing`). It gives that page the value on show, in one step of Undo, also one that was only typed. A line under the setting says where the two differ.

**One selected asset** takes the place of the sheet's sections (`InspectorAsset`, `AssetInspectorView`) until its × is pressed, a sheet is chosen or an editor is opened. A photo has title, credit, alternative text and caption, each with the way back to what its original says; when and with what it was
taken, its size and up to what size it prints; and where it is placed. A text has its length, the fields of its header and what is wrong with them, its syntax, the beginning, and where it is placed. What was typed goes to the asset it was typed for, whatever is selected by then.

**A photo in its box** has a bar below the canvas while its crop is edited (`EditBarContentView`): zoom, both turns, Reset Crop, and in its menu Replace Photo… (thumbnails with a search, `PhotoPicker`), Crop Values… (the middle and the zoom as numbers), the flips and Remove Photo. While the Inspector is
closed the bar also has the settings of the box and Caption….

### The automatic Book check

It draws the whole book, so it waits until 4 s after the last edit (1 s after any other change), and until the user is done editing in the page of every window, as the book is about to be another one (`BookParticipant.work`). It is of the book as it is, and leaves all that is being typed alone: it takes no field the keys away, enters nothing and saves no text. What is entered afterwards makes the next one due. `CheckOrder` (tested without the app) decides when a check begins, which one a change
makes useless and which need not run; `BookChecks` carries that out, once for all windows of the book. `SwiftPages.check()` reads the book, its sheets, pictures and linked files, the template and its types, and reads all of it again if something of it became another meanwhile, so that a report is of one state; it runs a check in a hidden page and is cancelled like
an export, which closes the page.

- **A change of the book ends the check that runs by itself**, at once. The badge keeps the last report. One by hand runs to its end, and is
  never answered from an earlier one. If a check of this very book runs when the user asks, in whichever window, they get that one's report; if one of another state runs by hand, theirs comes after it.
- **If the template's trust is taken back** the check that runs ends. One that the user asked for is made again, without the sites.
- **The cover is checked too**, in a page of its own (`?view=cover-check`), and its findings are added to the report (`PageReport`). A cover that could not be drawn is an error on it; the spreads are checked all the same.
- **A book that was checked before gets that report again**, after Undo, say. The last 8 reports are kept with what they are of (`SwiftPages`): the contents of the
  book's documents, the stamps of its other files, and how often what is outside the book was read again (pictures and previews, linked files, the sites the template
  may reach). `BookRevision` cannot tell: Undo makes a new one. The count only grows, so whatever changed there makes every earlier report unusable.
- **A report is not kept** if something could not be loaded or drawn (a code that ends in `-failed`: a map without a network, but not one from a site the user has not allowed), or if the book changed while a check by hand ran.

**The panel** (`BookCheckController`; `BookCheckPanelView` and `BookCheckState` in `Sources/UI`) is a utility window of its book that stays open while the book is edited. It opens from the status bar's badge,
Book → Check Book (⇧⌘K) and Check This Spread, which lists that sheet's findings alone. Findings are grouped by problem, with the titles and words of `CheckText`: `CheckPanel`
(both in `Sources/BookCheck`) makes the rows, with names for IDs and what tells each place from the others, and the window adds page numbers and pictures. A text goes by its first heading, as in the asset strip, or else by its file. A row's places are shown as pictures of their photos;
a place takes the window to its sheet and outlines its box. ‹ › step through the places and keep their position when the report is made again. Findings the app makes without a page (a template that does not
compile) are grouped by their code. Notes that are only good to know are listed last and counted nowhere.

### Edits from the page

The page never changes the book itself. It names each edit as [operations](agents.md#the-agent-contract) (`web/sheet/actions.ts`, `moves.ts`) and sends them to the app (`requestEdit`, `hostEdits.ts`) with the revision that it shows;
the app carries them out, saves the book and tells the page what changed. Edits queue in the page (`edits.ts`), so operations that say something of
the book, as a turn does of the crop, are a function of the book that the edit changed, never of the one on screen when the user asked. An edit from a page that shows an older book is
carried out only if everything it changes is still as the page showed it (`ifStale: .applyBeside`): an agent may have changed another sheet a moment ago. Otherwise it is refused, as it may mean another box than there is now.

An edit may instead say what it is meant for (`expects`: the layout of a sheet or page, a box with what is in it, values it replaces). The app then carries it out on the book as it is
by then, if that still holds there (`.applyIf`, `PageEditRule.swift`), as it does for a control of the Inspector: two quick edits of one sheet do not get in each other's way. The answer says
whether the book changed (`applied`) or was as the edit wanted it already (`unchanged`).

Where the change depends on the book, the page does not work it out but says what the user did, and the app says what that changes: a caption typed at a box (`saveCaption`: the
first caption of a photo switches on that the box prints it, `LiveBook.captionSwitch`), a layout chosen in the menu of a sheet (`chooseLayout`, carried out as a choice of the Layouts panel),
and Place on Current Spread, which never reaches the page (`LiveBook.plan(dropping:)`, as a drop). A turn or a flip is an operation of its own (`turn_photo`).

**An answer can get lost.** The page then does not know whether the book has the edit. It asks again, and the app makes an edit once however often it is asked for. Each edit has an `operationId`, `<page>/<n>`: a name that the page makes
for itself when it is loaded, and the number of the edit in the order in which they are sent (`hostEdits.ts`). `PageEditLog`, one for each page, has the rules, for edits and captions alike:

| What comes | What the page is answered |
| --- | --- |
| a number higher than all before | the edit is made |
| one of the last 100 that were answered, or one still being made, with the same content | the answer of the first time |
| the same number for another edit | `OPERATION_ID_REUSED` |
| an older one, whose answer was given up | `ALREADY_ANSWERED`: whether the book has it is not known any more, and it is not made |
| a lower number that never came, or a question for the answer alone (`answerOnly`) of an edit that never came | `NOT_MADE`, now and if it comes later: the page has sent others since, over which it would be made |

The order is what lets the log forget: beside the last answers it needs two numbers, and still makes none of the edits before them twice. It goes with the page, as a page that is loaded anew has another name and nothing comes from the old one
any more. The edits under way are made all the same.

A refusal is said once. An edit without an answer stays unresolved in the page (`edits.ts`) until the app has said what became of it; saving, closing, going elsewhere and agents (`WindowForAgents`) wait for that, and the user is offered Try Again, Discard and Cancel
where the app does not say.

### The menus on a sheet

The menus are the app's. A right click is the page's to understand, as only it knows what is there: it asks with `contextMenu` (the sheet, the page, the box and what is in it, and where). `PageMenu` (`Sources/App/PageMenu.swift`) then makes the menu of a photo or a text from
`BoxMenu`, and that of a sheet from `SidebarModel`, so it is the one that the sidebar has, with Check This Spread if the check found something there. Both go by the book as it is when the menu opens. Clear, the turns of a photo and the other edits of a box go to the edit queue
with what the menu said was in the box (`.applyIf`), so a box that was filled meanwhile is not touched; what opens an editor on the page goes back there (`editBarAction`, `openEditor`). Everything about the file of a box (choosing or replacing it,
Edit Text…, Quick Look, Show in Finder, in Assets, in Lightroom Classic or in Photos, Open in Obsidian) is in `BookWindowController+Page.swift`. In a run under test control a menu waits unseen for `{"cmd":"pageMenu"}`.

### The presentation

View → Presentation (⇧W) shows the book on the whole screen, from the selected sheet on; Present from Beginning (⌥⇧W) starts at the first. `BookPresentation` has a window without a frame over the screen
of the book's window, and in it a page of its own, `https://editor/presentation` (`web/presentation.tsx`), with the keys, clicks, overview and zoom of `src/Presentation.tsx`, which the web viewer shows too. It
reads the book, and has nothing with which to change it. The page tells the app the sheet on show and when it wants to end (`presentation`), and hears of a new version of the book (`bookChanged`).
Its surface fills the window (`IFSurfaceFillsWindow`): the page is as wide as the screen, not 1200 points as in the editor.

It is not a full-screen window of macOS, which would take a Space of its own. While it has the keys, the menu bar and the Dock hide, the zoom commands are its own and the item is End Presentation. The window and
the page go when it ends, with the book's window at the latest, and the editor is then on the sheet shown last. It is not offered while an editor is open on the page. A plain ⇧W is typed where a text has the keys.

### The text editor

Edit Text… opens a text in a window of its own (`TextEditorWindow.swift`, around `MarkdownEditorView`), one for each text; *Open in Default App* is beside it. The text view is the system's, for its find bar (⌘F, ⌘G), spelling and Undo; the fields of the header, the words, the preview and the
questions are SwiftUI. `MarkdownEditorModel` decides what is written and is tested without a window.

- **Saved while typing**, after a short pause, on ⌘S and before the window or the book closes: only what the user typed, and only over the text that was read. The book has one step of Undo for what is typed without a pause of a minute.
- **A version from outside** is taken over if nothing is typed that is not saved. Otherwise the window asks which to keep, and until then nothing is written. A text that is taken over is a step of Undo in the window, and if the user had typed there, a line says that it was replaced.
- **A text whose original is outside the book** asks first: *Edit Original*, or *Copy into Book* and edit that. The answer is kept while the book is open. The original is written in place (`LinkedText`), so it keeps its tags, permissions and hard links; that it is still the file that was read is looked at before the record is made, again just before the write, and after it. As that cannot be done in one step, the state folder
  records before it what was there and what is to be; the next opening finishes a write that was cut short, or, if somebody has changed the file since, keeps what was typed as a copy in the state folder and says where it is.
- **Closing, Duplicate, the two Reverts and Copy into Book** save the open texts first, and do not go on if one cannot be saved. While a book closes, and while its texts are copied into it, the editors take no keys.
- **A read-only book** offers no editor.

The preview is the system's reading of Markdown, not what the page draws.

### Edits from the native controls

A control sends with its edit what it showed when the user began: the revision of the book, the spread, the page, the layout and, for a photo, its box and file (`ControlBasis`).
The panels name the revision and the layout they are of. What may be done to a newer book is said by each sender, and a refused edit puts the book's value back into the control:

| Sender | On a newer book |
| --- | --- |
| Undo, Redo | `.apply`: they mean whatever came last. |
| Adding, duplicating, deleting and moving a spread, swapping its pages, choosing a layout or a blank page | `.apply`: they name the spreads, or the sheet and the layout, by id. |
| The page's menus: another text, a turn, a flip, Reset Crop, removing a photo or text, a layout | `.applyBeside`, as every edit from the page: refused if that sheet has changed, as the box may hold something else by now. |
| New Spread, Duplicate, Delete, Move and Swap Pages in the page's menu | `.apply`: the window's own commands, by the spread's id. |
| The first spreads of an empty book | `.applyIfEmpty`: pressed twice, they are added once. An unrelated newer book does not matter. |
| Settings of the whole book, also one that the template marks on a photo, and its format | `.applyBeside` (`BookSettingEdits`): refused if the same setting, or the format or the template, has changed since the control was drawn; the control then shows the book's value. An edit of a sheet or of another setting does not matter, nor does this window's own last step of the same control. |
| Settings of a page or spread, also one marked on a photo, the choice within a layout family | `.applyIf` the page still has that layout. |
| Settings of a photo in its box or in a photo set, Replace Photo | `.applyIf` the page still has that layout and the box that photo. |
| Placing what a layout set aside | `.applyIf` the page still has that layout and the box what the menu said: nothing, or the photo or text to exchange. |
| Discarding it | `.apply`: it names the photo or text and where it is stored. |
| The contents of a text | `.applyBeside`, refused if the text has changed: the whole of it is replaced, and with it what the newer book has there. |
| Settings of another box, marked on a photo | `.applyBeside`, refused if the page has changed: the control does not know which photo that box had. |

Every change of the book, whoever made it, reaches the page as `applyChange`: a `LiveChange` with the new data of the changed sheets, from one revision to the next. The page puts it into its project
and draws the sheet in a second frame behind the one on show, as after its own edits in Electron. If it cannot (it shows another revision, or the change brings a picture, a text file or a template), it answers
`taken: false` and takes the whole book, which `projectChanged` offers it. A frame that the page opens in between, for a sheet that is new, waits until the pages have that book (`BookPageServer`).

`swift test --package-path mac --filter AppSupportTests` tests the part without AppKit.

## Menus, Settings and logs

- **The menus** are `MainMenu.swift`, in AppKit. Those of Book act on the selected spread whatever has the keys; Delete acts on a thumbnail that has them. Pages on the web are opened with `Outside`, which only notes them in a check. A shortcut of the Electron app that
  macOS uses otherwise has the one of macOS: the Inspector is ⌥⌘I.
- **What the Electron app kept in its windows' storage** (the sizes of its panels, the arrangement of each book's photos, a hidden cover) is not taken over: these begin as this app has them (#803).
- **Settings** is an AppKit window with toolbar tabs (`SettingsWindow.swift`) around SwiftUI panes of `ImageFlowUI` (`SettingsPaneView`, `AppSettingsState`): General, Sources, Sync and Agents. The choices are `NativeSettings` (`Sources/Settings`): single values in the user's defaults, agent access and the storage in `preferences.json`, and all of it in that file where the app was given a folder ([0021](../../decisions/0021-what-is-kept-where.md)). If there is no `preferences.json`,
  what is in the Electron app's `settings.json` is taken over once (`LegacyImport`, `ElectronSettings`), the update channel and whether to look for updates included, but not S3 storage, which this app does not have, nor sync while the Electron app still waits for an answer which books sync (`syncBooksUnchosen`).
  A damaged `preferences.json` is kept beside the new one as `preferences.damaged-<date>.json`, one that cannot be read is not written over, and `app.log` says so.
  `mac/run.mjs` gives a run settings of its own (`--settings DIR`), but with `--edit`: otherwise a try-out would use up the takeover.
- **Other apps** (the plugin folder of Lightroom Classic, the settings of Claude Code, Codex and Antigravity) are only reached through `OtherApps`, which `AppServices` makes: in a check it has another home (`IMAGEFLOW_TEST_HOME`) and opens nothing. What a window asks of the user, hands to other programs, copies or beeps goes by the `AppPorts` it was given. ImageFlow is added by the app's own program where it has one (`AgentApps`).
- **Assets → Copy Imported Files into Book** is the book's own setting (`set_import_mode`, a command without a TypeScript counterpart).
- **The Dock** shows one share of all that is counted: originals prepared for an export, files being copied into a book, and downloads (`CombinedProgress`, drawn by `DockProgress`).
- **Notifications** (`WorkNotices`) are off until the user wants them, in Settings → General, and macOS is asked for permission then and never before. Where macOS refuses, the pane says so and leads to System Settings. `WorkNoticeRule` says when there is one: an export, a print or a download that took 10 s, or a sync that took a minute,
  ends or waits for an answer while another app is in front, and the same was not said since the user was last here. Each export window, download and the sync has one notification at most; a new one takes its place, and all go when the app comes to the front. What the user cancelled says nothing, nor does a sync that waits for the network.
  Anyone can read them on a locked screen, so they name no book, photo or folder and no reason. Books sync one after the other: a sync has ended when none has begun for 5 s. They go by `AppPorts`, so a check asks macOS for nothing and only notes them.
- **`app.log` and `sync.log`** are in `~/Library/Logs/ImageFlow`, the files the Electron app writes, too: starting and quitting step by step and what failed; how each sync ended. Help → Show Sync Log shows the latter in the Finder.

## Interaction notes

- A selected tile of the assets has a ring of 3 pt in the accent colour, grey while its window is not in use (`AssetTileRing`).
- The sidebar is 180–340 pt wide and the Inspector 200–360 pt (below some 225 pt its layouts are in two columns, else in four), with at least 400 pt between them for the canvas.
  ⌃⌘S toggles the sidebar and ⌥⌘I the Inspector, each at the width it had; ⌘1 focuses the sidebar. The rail of either (88 pt, pictures alone) is chosen in the View menu, by a
  long press of its button in the toolbar, or by dragging: an edge dragged past the minimum holds there, goes to the rail once the pointer is nearer to that,
  and past half the rail the pane is hidden, all in one drag and back again (`PanelMode.dragged`, which the assets go by too). A drag that ends at the rail or at nothing
  keeps the width from before. AppKit's own drag of a divider says nothing of a pointer beyond the minimum, so `DraggedSplitView` does it. The sidebar's button is over the sidebar while that is
  expanded, and at the leading end of the toolbar while it is hidden or a rail, which is no wider than the window's own
  three buttons. The Inspector's is at the trailing end, after the other buttons: the toolbar goes across the Inspector, which begins below it.
- A scroll of the canvas never selects a sheet: a click, the list and the keys do. The live editor stays on the selected sheet, also out of view; its edit bar
  is hidden until the sheet is back, unless one of its fields has the keyboard. Nothing changes a sheet that the user cannot see: whatever acts on the
  selected one first brings it into view (`BookWindowController.revealSelection`, which says what counts as in view). Delete, and any key for an open photo or element, only does that the first time;
  what is typed or pasted into an open text shows the sheet at once and goes in; a command, a setting or a click on the selected tile of the list shows it as it is carried out.
- The sidebar, the Inspector and the assets slide as they open, close or change their mode, all three for 0.25 s
  (`PanelMotion`), also while their edge is dragged from one mode to another: then to where the pointer is by the time they arrive (`PanelGlide`).
  Between a panel and its rail every thumbnail goes from its place in the one to its place in the other, and only what the rail has not, the words and bars, fades. Both places are computed
  (`SheetListLayout`, `LayoutGrid`, `AssetTileLayout`), and `PanelGlide` says how far the panel is, from 0 to 1 (`PanelSlide`, `AssetTilesModel.opening`), so a panel can turn round anywhere on the way. The content is laid out
  as wide as the full panel meanwhile, in whole points: a fractional width never settles in Auto Layout. A panel that is hidden keeps the look it had. The assets slide to the
  height that a key, VoiceOver or a double click of their edge gives them, too. Nothing slides with Reduce Motion, nor in the checks, which read the layout right after. The live sheet follows each step.
- A control of the sidebar, the Inspector or the edit bar keeps what is being entered (`SettingState`), whatever the
  book gets meanwhile: a text is committed on Return or as its field loses the focus, a slider as it is let go of, a
  colour and a date once the user pauses.
- The sidebar reaches from the top of the window to its bottom. The toolbar and the status bar go across the rest, above and below the canvas and the Inspector. ⌥⌘3 or the button at the left
  end of the status bar shows and hides the assets; its right click has the panel's modes.
- ⌘− and ⌘+ zoom the book, the middle segment returns to fit, ⌘0 does the same. The status bar says what is wrong with the book,
  spins while previews render or an edit runs, and names the selected spread.
- Keyboard: arrows, Home/End and Page Up/Down select; ⌥⌘↑/↓ move; ⌥⌘←/→ or ⌥⌘S swap; ⌘Z/⇧⌘Z undo and redo.
- While dragging over its own spread, the drag image shrinks to the grabbed page, which changes places with the other one when it is let go there. Escape ends a drag, and no other key does anything meanwhile.
- The list autoscrolls only within 28 pt of its edges, never while the pointer is over the dragged spread, and only
  after 0.35 s.
- Reorders slide for 0.3 s in the list and on the canvas; Reduce Motion turns that off.
