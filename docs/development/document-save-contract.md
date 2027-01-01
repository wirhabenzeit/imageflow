# The save contract of a book

In the Mac app an open book is a `BookDocument` (`NSDocument`, `mac/Sources/App/BookDocument.swift`) in front of a `BookSession` (`mac/Sources/Book/BookSession.swift`). This says who writes the book, what each callback of AppKit promises, and what the user sees until an edit is safe.

**An edit is safe when `BookDurability` says so, and at no other time.** Not when a callback of AppKit has been answered, and not because `isDocumentEdited` is false: to AppKit a book is never edited.

## Who does what

**The window settles drafts.** A draft is what is typed or chosen and is not an edit of the session yet. Nothing else knows of it, so it is settled before a save, a close or a quit:

| Draft | Settled by |
|---|---|
| Fields of the inspector and the other panels | `BookWindowController.settle()` |
| What the page has open | `BookWindowController.settlePage()`, the last step of `settle()`. A page with something open has 30 s; one that has reported nothing has 3 s and does not keep the window open. Which requests to the page may be outstanding is the matter of issue #787 |
| Text windows | ⌘S: `TextEditors.save()`. A text that is not saved does not hold up the rest of the book, but ⌘S then answers with an error that names it. Close and quit: `TextEditors.settle()`, which asks about such a text |

A draft of the first two kinds that is refused stops what was asked for. The user has been told why by then, so the answer is `CocoaError.userCancelled`, which nobody reports a second time.

**The session alone writes the folder.** It saves by itself 0.3 s after the last edit and at the latest 2 s after the first, and after a failure again in 2, 5, 15 and then every 60 s. ⌘S, closing and quitting only ask for that at once. A save

- replaces files *in* the folder and never the folder. The inode, by which the document, the Finder, iCloud Drive and the book's state on this Mac know the book, stays;
- writes a record to the state folder before it replaces the first of several files. After a crash the next opening finishes the save from there, in the same folder;
- compares each file with what the session last read. Another program's version is never written over unasked.

**AppKit writes nothing.** `NSDocument`'s own `read`, `write`, `writeSafely`, `fileWrapper`, `data`, `duplicate`, `revert`, Save As and Versions would put a new folder in place, or read past the session. Each is refused and noted (`AppKitRefusals`; the tests want no notes). `super` only moves and renames. `autosavesInPlace` is true, as a book saves itself, but `hasUnautosavedChanges` is false and `updateChangeCount` does nothing, so AppKit never sets about it.

## What each callback promises

| Callback | Promises | Does not promise |
|---|---|---|
| `save(_:)` (⌘S) | `save(to:…)`, and says what went wrong. A conflict brings up the question which version to keep | |
| `save(to:ofType:for:completionHandler:)` | `nil`: every draft and every edit made before the call is on the disk. An error: something is not, and is still in the book. The session keeps trying | That nothing is unsaved: there may be newer edits. That the window shows it already: the dot follows `durability`. Any other place or operation: refused. After `patience` (10 s) it answers `stillSaving`, and the save goes on |
| `autosave(…)` | Nothing: `nil` at once | That anything was saved |
| `savePresentedItemChanges(…)`: another program is about to read, coordinated | `nil`: the disk has every edit the session had. Also for a book that is open for reading only or whose session has closed, which have nothing to save. An error within 5 s otherwise, and the system refuses the reader rather than give it an old version | Drafts: a reader gets the book, not what is being typed |
| `relinquishPresentedItem(toReader:)`, `(toWriter:)` | The other program goes ahead at once. Saves are coordinated themselves, so neither comes in the middle of one. After a writer the session looks at the folder | That there was nothing to save |
| `presentedItemDidChange()`, `presentedSubitemDidChange(at:)` | The session looks at the folder. It takes in what does not touch unsaved edits; the rest is a conflict | That something has changed. Its own saves do not come this way |
| `presentedItemDidMove(to:)` | `fileURL` and the session follow the folder, with what is unsaved. The next save is written there and nothing at the old place, also if the folder moved in the middle of a save | A save. Following to another disk: that is a new folder, and the book is `missing` until it is certain that it is no copy |
| `move(to:completionHandler:)` (Rename, Move To) | As above, once the session has followed, also to another disk | A save |
| `accommodatePresentedItemDeletion(…)` | The other program may delete. The book stays open, as the only good version | That the deletion is safe: the book is `missing` from then on, and closing asks |
| `canClose(…)` | True: everything is saved, or the user chose Don’t Save or has a copy with everything. False: the book is open as before | An answer soon: the user may be asked. During a quit it is false at once, as the quit closes the books |
| `close()` | The window goes. If AppKit calls it unasked, a session with unsaved edits stays, keeps trying, and is found by the next opening or the quit | That the book is saved: ask `canClose` first |
| `applicationShouldTerminate`, `BookDocumentController.quit()` | `.terminateLater`, then true as for `canClose`, for every book, also those without a window. False: a Cancel. No unsaved edit is lost, and what was given up is dropped only after the last question | That every book is still open after a Cancel: one that had closed by then stays closed |

Between the end of its session and the end of the app a document keeps its window, so that macOS can note it for the next launch (`endedDuringQuit`). A quit that is cancelled closes these windows.

**While a save waits for the page** it holds the document's file access, which ends only on the main thread. A synchronous file access there meanwhile would stop the app for good (#900). None of these takes one; the tests measure that the main thread goes on:

| Meanwhile | What happens |
|---|---|
| `move(to:completionHandler:)` | The save and the move are both answered, and the book is saved at its new place |
| Another program moves the folder, coordinated | The save is answered and the document follows |
| The window is closed | The book closes once it is saved |
| Save As, Duplicate, Revert, Versions, Lock, iCloud | Refused before they touch the folder (`AppKitRefusals`) |

The tests call `move(to:)` and do not type a name into the title bar, which a window in the background does not allow.

## What the user sees

`BookDocument.show(_:)` is the only way from the session to the window, and runs for each value of `BookSession.durability`.

| `BookDurability` | Means | The window |
|---|---|---|
| `current == durable`, no `problem` | Saved | No dot |
| `hasUnsavedEdits`, no `problem` | Pending: `pending` names the documents. `writing` is set while a save runs | The dot. Nothing in the status bar, as it is over in a moment |
| `problem`: `notWritable`, `diskFull`, `saveFailed`, … | The last save failed. The disk has `durable` | The dot, and in red “Your last changes are not saved.” with the reason, in front of every other message |
| `problem == .saveInterrupted`, `writing` set | A save could neither end nor be taken back. The disk has some of each version, and the record | The same. The next save or opening finishes it |
| `problem == .unresolvedConflict`, `durable == nil` | Another program changed what is unsaved here. Nothing is written until one version is chosen | The same, and the question: Keep My Version, Use Version on Disk, Decide Later. ⌘S asks again |
| `problem == .missing`, `durable == nil` | The folder or its disk is gone | The same. The session looks for the folder every two seconds |
| `problem == nil` again | Recovered: a save has succeeded, or the reason is gone | “The book can be saved again.” The dot goes with the last unsaved edit |

`hasUnsavedEdits` is also true without an edit where the book in memory may be the only good one (`missing`, or manifests on the disk that cannot be read), and never for a book that is open for reading only. While it is true macOS may not end the process without asking (sudden termination is off).

What macOS keeps of a window is its book and its sheet (`BookWindowState`), never that something was unsaved. Unsaved edits are only in memory: closing and quitting get them to the disk or ask, and only a crash can lose those that no save had begun to write.

**When closing or quitting is not safe** a sheet on the book's window gives the reason and four answers:

| Answer | Then |
|---|---|
| Try Again | Saves again, and asks again if that fails |
| Save a Copy… | Writes a book of its own with everything unsaved, then lets this one go. It is asked again if the copy fails or an edit came meanwhile |
| Don’t Save | Drops the edits. In a quit, only once nothing is left to ask |
| Cancel | The same document, session, edits and Undo as before |

## Tests

`mac/Tests/AppTests/DocumentSaveContractAppTests.swift` holds the document to this in the running app, `mac/Tests/BookTests/BookDurabilityContractTests.swift` the session at each step of a save. `DocumentLifecycleAppTests` has the questions the user is asked, and `BookSaveTests` a crash at every step.
