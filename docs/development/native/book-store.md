# The book store

How a book is opened, saved and kept whole. Part of [How the native app works](index.md). Paths such as `Sources/Book` and `web` are below `mac/`.

`Sources/Book` (`ImageFlowBook`) owns an open book in Swift: it opens a book folder, holds its state and Undo, saves it and
notices changes from outside (#612). See [Books as documents](documents-and-window.md#books-as-documents) for how the app uses it. What a
command does to a book is asked of `BookRules`, which `SwiftBookRules` is in the app and rules of their own in the tests of the store: a `BookEdit` goes in, and a `BookChange` comes back, with the new
contents of the files, a label and an `EditReport` of what was done. Each `BookSnapshot` has the `LiveBook` of [the document core](document-core.md#the-document-core) with it (`HeldBook`): the one that the edit made, also
after Undo and Redo, or, for a state that came from the disk, one that is read when it is first asked for. `BookSession` is the entry point.

The native app replaces ImageFlow 1.0 on every Mac. The store reads and finishes what 1.0 left; 1.0 cannot read what the
store leaves on this Mac. The book folder itself stays in the format both know.

**What is on disk.** A book is a folder with `project.json`, `photos.json`, `template/`, `photos/`, `texts/`, `files/` and
derived files (`assets-meta.json`, `mirror.json`, `mirror/`), which the store leaves alone. The store holds the two
manifests and `texts/` as bytes, and a save writes only the files that changed. It reads their JSON only as far as it needs
(`JSONObject`), accepts what JavaScript accepts, and never writes it anew. Of `template/`, `photos/` and `files/` it
knows which files there are and their stamps.

**Revisions** are random UUIDs, one per published state. Render URLs and commands only hand them
back, and `NavigationRule` and `HiddenPageRules` require their shape. The preview cache is keyed by content, sync hashes the
folder itself (`computeBookStateRevision`), and an agent's `expectedRevision` is 1.0's own hash of the files.

## What is shown and what is safe

An edit is answered when it is committed in memory. It never waits for the disk (ADR 0018). The session saves by itself:
0.3 s after the last edit, and at most 2 s after the first that is not saved (`BookSaving`; `.onRequest` leaves it to the caller).
Saves follow one another and write the latest state, so revisions in between may never reach the disk.

`current.durability` and the stream `durability` say how things stand:

| | |
|---|---|
| `current` | the revision that is shown |
| `durable` | the newest revision of which every document is on disk: flushed by the store, or read from there as another program left it. nil when none is known to be: another program changed a document beside unsaved edits or broke a manifest, or the folder is `missing` |
| `writing` | the revision a save is writing, or could not end writing |
| `pending` | the documents whose present contents are not known to be on disk |
| `hasUnsavedEdits` | what the document's "edited" mark shows. Also true while a save runs whose edits were undone since: it puts them on disk; and without an edit when the book in memory may be the only good one, because its manifests on disk cannot be shown or the folder is `missing` |
| `problem` | why the book cannot be saved now, with or without edits |

A save takes the snapshot it finds when it begins and vouches for that one only. What is edited while it runs stays unsaved and gets a save
of its own. `save()` includes the edits asked for before it, returns when they are safe, and names the revision: call it before another
process reads the book. With `within:` it throws `stillSaving` after that time, and the save goes on.

**What a crash loses**: the edits made after `durable`. An edit is on disk at the latest 2 s after it was made, plus the save it was made
during and its own (15–25 ms each on a real book), and plus any wait for another program that holds the folder. While saves fail, or a conflict
waits, it is everything since the last good save. The Undo history is only in memory,
as before: after a crash, or after closing, there is none. The next opening finds the durable revision, or the one that was being written, whole.

**When a save fails** the edits stay and more are taken. `events` says why once (`saveFailed`: `diskFull`, `notWritable`, `busy`, `saveInterrupted` or
`saveFailed` with the system's words), and again only for another reason or after a success. What `save` or `close` has told its caller is not repeated there; a failure after the caller gave
up is. The session tries again after 2, 5, 15 and then every 60 s,
and at once when `save()` is called. A folder that is gone (`missing`) is saved to when it is back; a conflict waits for `resolve`.

**Closing.** `close(within:)` refuses further edits, saves, and gives the book free: `.closed`. If the edits cannot be saved, or not in time (10 s), it
answers `.notSaved` with the reason; the book is then still open and locked, takes edits again and goes on trying. The app asks the user: try again,
save a copy, decide the conflict, or drop the edits with `abandon()`. A save that has begun is never cut short, and until it ends the book stays locked.
A book without edits is also refused if its manifests on disk are broken or its folder is gone. Otherwise it closes at once, whatever another program or the rules
hold up. The limit is for the whole call. If someone calls `abandon()` meanwhile and edits are dropped, the answer is `.abandoned`.

**Edits in a queue.** `close`, `prepareToClose` and `closeAll` first wait for the edits that were submitted to an `EditQueue` before (`waitBeforeClosing`), within the same limit. If one of them
takes too long the answer is `stillEditing`: the book stays open and nothing is dropped. An edit submitted later waits for the outcome: if the book takes edits again it is carried out, and
if the book closes it is refused. What is given directly to `BookSession.apply` is not waited for.

`close` has two halves. `prepareToClose(within:)` refuses edits and saves, and keeps the book open and locked; then `finish()` closes it, or `resume()` takes edits
again. `finish()` drops nothing: if the book in memory has become the only good one in between, it answers `notSaved`.

**Letting go of a session** without closing it loses nothing: it keeps itself while `hasUnsavedEdits`, so also without an edit when it has the only good version, and
the book stays locked until then. That can last until the app quits: saves go on failing, a conflict waits, the folder never comes back. The app finds
such a session with `BookSession.session(at:)`, before it opens a book or when that throws `alreadyOpen`, and goes on with it instead of a new one. With `.onRequest` nobody
would save the edits; that is a mistake of the caller, and stops a debug build.

**Quitting.** `BookSession.live` are all sessions that have a book open for editing. `closeAll(within:)` closes all of them or none, and returns those that cannot be saved, with
the reason. (Except when a book breaks on the disk while others still save: then only that one is returned and goes on, and the others are closed.) The app asks, and calls it again or `abandonAll(within:)`. Both end in a bounded time. While something is unsaved the session holds off sudden termination
(`ProcessInfo.disableSuddenTermination`), from before an edit is answered until it is safe, so an app that supports it need not do anything itself.

**Listening.** `updates` tells of every change of the book and of its history, whoever made it, numbered in the session's order. A listener gets the latest state only, with the steps it
missed (up to 20). [The edit queue](document-core.md#the-edit-queue) is fed from it. Each call of `events` and `durability` is a listener of its own, too. `durability` begins with the present state, `events` with what is wrong now (a conflict, a missing
or unreadable folder, a failed save). Notices that came before anybody listened go to the first listener, that is, to the first use of `events`, whether it reads on or not.
A listener that does not read misses the oldest of more than 1000. If a book cannot be opened after all, because it does not read or the rules refuse it, what the attempt
put back or kept is not told: the files are there, and the next opening has nothing to say of them. `BookError.recoverySuggestion` says what the user can do.

**Another program changes the book while a save is planned or under way:**

| It changes | What happens |
|---|---|
| a file with unsaved edits, before the save replaces it | what the save replaced already is taken back. Theirs is on disk, ours in memory: `conflict`. Nothing is saved until `resolve` |
| a file that this save has replaced, or replaced earlier | ours was saved, theirs is newer. It is taken in (`reloaded`), and Undo forgets the steps of that file. With newer edits of the file: `conflict` |
| another file | both stay. It is taken in at the next look, and Undo keeps the steps of the other files |

The first is found by the save itself. The others show in `durability` once the session has looked at the folder, as the system reports the change.
The questions of `session.question` are about which book a folder is; none was needed for these.

## How a save writes

- A save of one file is one atomic exchange. The old book or the new one is on disk at every instant (but see HFS+ below).
- A save of several files writes a record (`pending-save.json`) into the state folder first, then exchanges the files one by
  one. Between the first and the last the folder holds some of each: every file is whole and the book opens, but a program
  that reads it at that instant, or after a crash before ImageFlow opens it again, sees the mixture. The next open for
  editing finishes the save. The record also names the manifest that the save did not change. If any of these files was changed
  since, all stay as they are, and the record is set aside and reported.
- An error during a save takes the exchanged files back. If that fails, or a file cannot be read to tell what it holds,
  `save` throws `saveInterrupted` and removes nothing it is unsure of. The next `save` reads the folder and goes on from what is there. What the
  interrupted save has put in place is the session's own, not a change from outside. It is flushed before it counts as safe, and before the record goes.
- The exchange (`RENAME_SWAP`) hands back the displaced file. If it is not what the session last read, another program wrote it
  meanwhile: it goes back in place, and the save ends as a conflict. If it cannot go back, it is kept in the book folder as
  `.imageflow-write-kept-….tmp`, which nothing reads or sweeps, and reported. If even that name cannot be given, the state folder notes the file (`doubt-…`), and no staging
  file is swept before it has one. If that note cannot be written either, the store remembers the file until the app quits, and only then may the next opening
  sweep it. A book that was moved to another disk, or copied, has the notes of all state on this Mac looked through. **On another Mac there is no such note:**
  a book that is opened there before it was opened again here loses the file.
- A program that had the file open may write into the displaced one. It is read again when all files are in place (a change takes the whole save back) and
  once more just before it is deleted (a change takes back that file). What such a program writes after that instant is lost; nothing can tell.
- A program may also *replace* the displaced file under its hidden name. On macOS 26 `Data.write` with `.atomic` first asks the system where the file it replaces is.
  When that falls into the instant of the save's rename, the answer is the staging name, and the new version goes there when it is written, perhaps after the last look.
  So the displaced file gets another name before that look, and is deleted under that one. What comes to the old name before the look goes in place; what comes later is kept
  (`.imageflow-write-kept-….tmp`) and reported at the next save, look or opening, also after a save that was taken back or interrupted.
  For this the store remembers every hidden name a file of the book has had until the app quits, and never deletes what it does not know there. The session looks at them once more when it
  ends. For the next opening each save notes its names in the state folder (`names-….json`: paths, digests before and after, names) before it moves the first file. The last eight
  notes stay, also when the book is opened or an interrupted save is finished, as something may still come. A note that cannot be read stops nothing: then every
  hidden file nobody knows is kept and reported. Nor does a hidden file that holds only what is known and cannot be removed (locked, or held open on a share): it stays until it can. What is *not* known and cannot be
  kept stops the opening, not a save. What is kept is written down first (`sync/pull-kept.json`), so that the next opening reports it if the app ended before the user was told. **Not covered:** (1) *a power loss.* The note is not flushed, as every save would wait for the disk once more; it survives the end of the process, however
  that comes. (2) A version that arrives more than eight saves after its own, when the app has quit in between. The same if an opening finds
  a file aside that no note tells of (HFS+, a save of another Mac), and the process ends between the two looks at it. (3) A book
  that is opened on another Mac first, which has no such note.
- HFS+ has no such exchange, but can give a file a name only if the name is free. There the old file is moved aside
  (`.imageflow-write-old-….tmp`, always the same name for the same file) and the new one takes its place, unless another program was quicker: a conflict. In between
  the file is missing for an instant for whoever reads it. So a save of one file has a record there, too, and the next opening brings the file back. Where the record
  is not, on another Mac, the name itself says which file it is (the path in Base64; a path too long for that must be listed in `project.json`). Opening the book, or a look
  while it is open, puts a missing file back and says so (`broughtBack`). If the file is there, nobody knows which version is newer: the one that is aside is kept and
  reported (`kept`), also where the new version had been saved and only the end of the save was cut off, so that nothing is lost and the notice says nothing new.
  A file whose folder is a file now is kept, too. If the text was deleted after such a crash, it comes back. Read-only, the file is read where it is. A missing manifest is refused read-only as long as opening for
  editing can put it back.
- exFAT, FAT and some network shares have neither. There the old file is kept open, so that writes into it are found as above. A file that *takes its
  place* between the last look (its inode, right before) and the rename is lost. The same instant is there again when a save is taken back.
- `exchangedata`, which HFS+ also has, must not be used: with another program replacing the file at the same time it hung in the system (macOS 27.3).
  The process could not be killed, and no disk image could be made or ejected any more.
- A call of the system that is interrupted (`EINTR`) or finds the file busy (`EAGAIN`) is made again, up to ten times within a quarter of a second
  (`BookFiles.call`). The store itself says `EAGAIN` when a file was written to or replaced while it was read, and reads it again. If that does not
  help, the file cannot be read *now*: that is never taken for "it is gone", for its contents or for the end of a folder. The save fails, is taken back and is
  made again after 2 s. A rename that was made although the system says it was interrupted is not made twice. A flush is never replaced by a weaker one for this.
- Files and folders are flushed with `F_FULLFSYNC`. A power loss is covered as far as the disk honours it; tests cover killed processes only.

A call of the rules is given up at once when its task is cancelled or the book closes. It has no time limit: the rules compute in the app's process, and the one thing they wait for, a page that says what
the template declares, has [a limit of its own](document-core.md#the-document-core). `save()` waits behind a call, as it includes that edit. A save of the session's own does not,
unless a change from outside is being taken in.

## State of this Mac

State is outside the book, in `<books>/<bookId>/`; the caller names the folders (`BookLocations`). `home.json` in it names the one book
folder that may use it: path, volume UUID, inode, birth time, and a digest of what the book held when last seen (the bytes of the
manifests, texts and template, and names and sizes of pictures and files). In doubt a folder is a copy, because two books' sync and
history cannot be taken apart again once mixed. `session.bookID` is the id the state is kept under.

**Opening writes nothing into the book**, except to finish an interrupted save. A book without an id (before ADR 0010) and a copy
get theirs with the first save that writes something, as in 1.0; so a disk that cannot be written, a shared folder and a book that is only
looked at stay as they are. Until then the id is reserved: the state folder already has its name, and is found by the book's
folder. If another Mac saves such a book first and its id arrives, that one is taken instead, so both agree. If both save before they see
each other's file, the ids differ, and the user is asked (`otherID`). While a book is open its id is the store's: edits, Undo and other programs do not
change it. Because `project.json` may still have another id, whoever tells books apart (sync, an agent) must ask `bookID`.

### One writer across both apps

A Mac may have the Electron app (1.1, the bridge) and this one, and a book is edited by one process. Both take **one lock of the
kernel**, before anything else is done with a book that is opened for editing, and hold it until the book is closed (#821):

- **The file** is `<books>/writers/<inode>-<birth time in ns>.lock`, empty and never removed. Here `FolderLock` takes it with
  `flock` (`Sources/Book/BridgeLock.swift`), from `BookClaim.hold()`: the session calls that before it puts manifests back or
  finishes a pull, and `settle()` calls it for everyone else. The bridge has no `flock` and starts `/usr/bin/lockf` on the file, which
  runs `cat` on a pipe of the app; when the app is gone, however it went, the pipe closes and `lockf` ends (`desktop/shared-lock.ts`).
- **A folder that is no book gets none**: that is looked at first, only reading, and once more when the lock is held. So there is one empty
  file for each folder that was opened as a book, however often. They are not cleared away: whoever removes one while the other app is between opening and
  locking it makes two locks of one book, and `lockf` does not look whether its file is still the one of that name.
- **The folder that is opened is the one that is locked.** A program that does not coordinate can put another folder in the book's place meanwhile. So
  its inode and birth time are compared with the lock's once that is held, and again after the book was read; if they differ the opening is refused
  (`busy`), and the next try takes the lock of the folder that is there.
- **Its name is the folder's**, not the path's and not the volume's: a rename keeps the lock and a copy has its own. The volume is
  left out because each app finds its UUID in its own way, some volumes have none, and a device number changes when a disk is
  connected again. A file of its own, and not `<books>/<bookId>/writer.lock`: the state folder is found only once it is clear whose a
  `bookId` is, and is renamed and set aside on the way. And not the book folder: the app's folder is on the startup disk, which has locks.
- **Either order, and both at once:** the kernel gives it to one. The other is refused, `alreadyOpen` here and "already open for
  editing" there, before it has read anything for recovery or written anything. **A crash frees the book:** the kernel drops the lock
  with the process. There is no record to judge as stale and no socket to ask.
- **A lock that cannot be taken** (`<books>` on a volume without locks; in the bridge also a Mac without `/usr/bin/lockf`): the book
  is not opened for editing, and the error says why. Reading it needs no lock.
- **The bridge's `lockf` ends while the bridge runs** (somebody killed it alone): the bridge takes the lock again at once. Until it
  has it, and for good if this app took it meanwhile, the bridge counts the book as not locked and saves nothing to it; the edit
  fails with the reason, and the book has to be closed and opened again.
- **A book moved to another disk** while open (`moved(to:)`) is another folder: its lock is taken before the old one is let go.
- `<books>/<bookId>/writer.lock` stays what it was, the lock of the state, between sessions and syncs of this app. The bridge still
  looks for it too (`desktop/native-lock.ts`), for the native betas that took only that one.
- **What is finished in a book needs it.** `PullRun` and `ElectronPull` take the `FolderLock` as an argument and compare it with the folder,
  so no pull is finished without it. Where a pull follows a folder that was moved to another disk, the lock of the folder it was is taken
  as well: a bridge that had the book open then still has its record.
- **It is the only thing asked** (#803). This app no longer looks for the owner of Electron's own lock, which answers on a socket. The oldest
  bridge that is still expected beside this app has the lock of both: `1.1.0-beta.9`, and `1.1.0` in the stable channel.
- **Accepted:** a 1.0.x and the betas of 1.1 up to `beta.8` take no such lock. Nothing keeps one out of a book that is
  open here, in either order, and both would save it. The bridge is the release that is meant to stay installed beside this app.

`BookBridgeLockTests` has both orders, both at once and the end of the bridge, with `lockf` and `cat` standing in for it as it starts
them itself; `tests/shared-lock.test.ts` has the same for the bridge, with `lockf` standing in for this app, and kills the bridge itself.

| The folder that is opened | Its `bookId` | Its state |
|---|---|---|
| is the home, also renamed or moved on its disk | stays | the same |
| is the home, and `project.json` went back to the id of the book it was copied from | its own | the same |
| is the home, and has the id of another book on this Mac | its own | the same (`idKept` notice) |
| another one, the home exists | a new one | new (`newID` notice) |
| another one, the home is gone or in the Trash, same content | stays | the same: it was moved to another disk |
| has no id | a new one | from 1.0, if any |

**What only the user can say** is in `session.question`. Until the app calls `answer(_:)` the store does what cannot mix two books, and asks
again each time the book is opened. State that an answer replaces is kept beside, as `<bookId>-replaced-…`.

| `question.kind` | Until answered | `.same` | `.separate` |
|---|---|---|---|
| `moved`: the original's disk is not connected, or is exFAT or FAT, which cannot say where a folder went | new id, new state | takes the original's id and state. The original, if it returns, is the copy | stays as it is |
| `restored`: the original is gone and this is another version, such as a backup. `unfinishedSave` says that a save never ended in it | same id, new state | takes the old state back; an unfinished save in it is set aside, not finished | a new id |
| `displaced`: this folder came back, as from the Trash, after another took its id | new id, with its own history and approvals, no sync | takes id and state back; the other folder is asked when it is opened | stays as it is |
| `otherID`: the home of a book has an id that was never seen here | the new id, new state | takes the known id and state back, also when the other id arrives again | stays as it is |
| `unseen`: the id was never seen here. The app asks its sync store, and answers `.same` itself if that does not know it | same id, new state | stays as it is | a new id |

`answer` refuses with `stillThere` when the original has turned up, and with `alreadyOpen` when it is open. The approvals of an old
state replace those given since the question was asked.

**A book that cannot be written** (permission, a read-only disk, locked in Finder) is refused for editing with `notWritable`, and leaves no
state. The app then opens it read-only. Read-only writes nothing anywhere; `session.approvals` has what the user allowed, also from 1.0.

**A disk that is disconnected** while the book is open: the session reports `missing` and looks every two seconds until the folder is back
(`found`). `rescue(to:)` writes the manifests and texts, with unsaved edits, elsewhere as a book of its own; template and
pictures are not in memory, and it returns which are lacking.

### What the Electron app left

`ImageFlowLegacyImport` (`Sources/LegacyImport`) is the only code that reads it (#803). The store has no word of Electron: it asks `FormerApp` and `FormerBook`, which
`BookLocations` carries, and the app puts them there (`Sources/App/DocumentLaunch+Legacy.swift`, from `LegacyImport.locations`). No portable module knows of the import, and `DocumentLaunch`
only asks whoever puts the app together for these locations. The module is to leave the app whole (ADR 0018).

**Once, at the start.** `DocumentAppDelegate` calls `LegacyImport.atLaunch`, the one call there is: the settings and the recent books at once, then in the background each book folder
that `persistence/`, `source-access/` or `source-cache/books/` has something of. **The record** is `<books>/legacy-import/`, one small file per item (`settings.json`,
`recents.json`, `book-<key>.json`): `taken` says that what Electron had was copied and is never read there again, so that nothing old comes back when state is lost here;
`waiting` says why the item is not done. There is no mark for the whole: a start that is killed anywhere is followed by one that goes on with the next item, and running it
again changes nothing. No release is asked for: a Mac that was updated, one where this app was downloaded beside the old data, and one restored from a backup all find what
the record does not call done. `<books>/taken-over/<key>`, which builds before the record wrote, still counts as taken. A Mac without Electron's files gets no record.

**Without the book.** The key is `volume-<volume UUID>-<inode>-<birth time>`, which is the folder itself, as `home.json` records it. So for a book whose sync record names
its `bookId` the state is made at the start (`BookClaim.begin`), also when its disk is away: history, approvals, the index of previews and the sync record, with a home that
names the folder and, if Electron's list of recent books has the id once, where it was. The book is found by that when it is opened. It then waits as `bookNotSeen`.

**What waits for the book**, and is settled by the store when the book is opened, exactly as before:

| `waiting` | |
|---|---|
| `bookNotSeen` | the state is here; a release before ADR 0010 may have left a journal inside the book |
| `interruptedSave`, `stagedPull` | Electron left a save or a pull unfinished. They are finished in the book, forward. Found again at each start, also for a book that was done: then Electron was used since |
| `idInBook` | the book never synced, its record names no `bookId`, or the book that is there has another one |
| `folderUnknown` | the key has a device number for a volume without a UUID, which says nothing when the disk is away |
| `idInUse` | this Mac has state under the id or of the folder already, or another folder of Electron's may be the book with that id (below) |
| `unreadable`, `failed` | nothing waits for the book: the record of the sync is damaged, or a step failed and the next start tries it again. Only these are in `LegacyImport.leftOver` (#810) |

**When it goes:** with 1.3.0 (ADR 0018). `LegacyImport.leftOver` stays, by which a later release sees what was never taken over.

The first opening for editing of a book that was not imported at the start takes over as before, and notes it in the record. What is found under the key:

| 1.0 | |
|---|---|
| `persistence/<key>/pending-save.json`, or in the book's `.imageflow/persistence/` | finished first, then removed |
| `…/writer.lock`, `writer-lock-acquire/`, or in the book's `.imageflow/` | not looked at. The bridge (1.1) is kept out by [the lock both take](#one-writer-across-both-apps), a 1.0 by nothing |
| `…/history/ledger.jsonl`, or in the book's `.imageflow/history/` | copied once, and continued in the same format (see [Agent access](agents.md#agent-access)) |
| `…/sync/sync.json`, `sync-marks.json`, `sync-cover.json` | copied byte for byte (the marks name `sync.json` by its digest) if it is of the id the folder keeps. A folder that gets a new id keeps only `enabled: false`, `startWith` (if it never synced) and `copiedFrom` |
| `…/sync/sync.json` with an unfinished pull | finished first, or given up as 1.0 would, when the book is opened for editing ([A pull that Electron left unfinished](#a-pull-that-electron-left-unfinished)). Reading it only is refused |
| `source-access/<key>.json` (linked originals, folders, sites, trust), or the older files by device number | copied to `approvals.json`, from which the conversion takes the linked originals to `locations.json`. It is found by the folder itself, so a book cannot claim another's by its `bookId` |
| `source-cache/books/<key>.json` | copied to `sources.json`: how a picture's preview is found while its original's disk is offline. The previews stay in `source-cache/`, so that must not be deleted |
| the arrangement of the photos and a hidden cover, in Electron's `localStorage` | not taken over |
| `…/sync/staged/`, `import-*.json`, `save-*/`, `writer-*` | left. A copy that an import was killed over stays in `photos/` |

When several folders had one id in 1.0, the book is the one that syncs, whichever is opened first; then one that synced and was stopped, as by
"Sync This Copy Instead". A record of a sync from before records named the book counts for the id in its folder's `project.json`; if that folder's
disk is not connected, it cannot be known and does not count.

Limits: a clone of a whole disk has the same volume UUID, inodes and birth times, so its books count as the same folders. Only a
clone or restore with an *older* version is noticed, and reported (`olderBook`); it uses the state all the same. A copy that was cut short by a crash is removed when the next
book is opened. A copy made by `copy(to:)` of a book that syncs begins with a `sync.json` that says where its originals
are in the sync store (1.0's `copiedFrom`, `SyncRecord.CopySource`), and nothing else: it does not sync by itself.

## Changes from outside, and Undo

Whoever opens a book says who tells the session that something changed (`OutsideChanges`, without a default). On the Mac that is `.watched`: the session watches the folder with FSEvents.
With `.reportedByHost` it watches nothing, and the host calls `checkOutside()`: once when it has begun to listen, for each change it hears of, as from an `NSFilePresenter`, and when the app
comes to the front. Off the Mac there is only the latter, so that a host for the iPad cannot leave it out unnoticed. The store then reads the folder and compares, so its own
saves need no bookkeeping. A changed file without unsaved edits is taken in. One with unsaved edits is a conflict, which blocks saving until
`resolve` keeps one side; the two manifests count as one file here. Taking the version on disk is a step of Undo. Manifests that cannot be
read or that the rules refuse are reported and the last good book stays. A renamed book is followed.

Undo steps hold only the files they changed. A change from outside removes the steps that touched the same files and those
before them, instead of all. Undo restores bytes. The rules replay the step instead where a change that is not undoable came
in between, and where Undo would take a photo or file out of the book's list: an imported file stays listed, since its
copy stays in the folder. A photo of Lightroom or Apple Photos has no copy there, so Undo of its import takes it off the list again, as in 1.0
(`BookChange.takesSourcesBack`). Revert to Last Opened keeps it listed.

Where a source is does not go back, also not for one that the book did not list when the step was taken. The session remembers the place of every source that was located or renamed since the
book was opened (`SourcePlaces`), by its id. A step, or the book as it was opened, that names an older place is not restored byte for byte but by the rules, which put the source where it is (`BookStep.moved`). The steps themselves are not rewritten.
Only a step that itself exchanged the places, as taking the version on disk does, takes them back, if the file is still there. Taking that version also moves a text whose new name was not saved yet to where the book now lists it.

## Taking in a synced version

`BookSession.takeIn(_:)` makes the open book a version that somebody has downloaded or merged and staged. It knows no network and no store. `SyncEngine` calls it. The caller
puts every file that differs, named by its SHA-256, into `stagingFolder()` and hands over a `StagedVersion`: the version (`SyncedSnapshot` in `Sources/BookRules`), the state revision of the book
it was made from (`basedOn`), and what is then "last synced". The answers:

| `SyncTaken` | the book | the marker |
| --- | --- | --- |
| `applied` | is the version, on disk and in memory, as one new revision | gone, `lastSynced` is written |
| `mergeAgain` | is another one than the version was made from. It is saved and comes with the answer | never written |
| `refused` | as before | never written |
| `unfinished` | a disk error after the marker: half of each on disk, the old one in memory. No edit is taken, the session tries again, else the next opening finishes it | there |

Only `CancellationError` is thrown, and only when nothing was changed.

**The order.** In front of the marker (steps 1 to 4) nothing of the book changes; behind it, it only goes forward.

1. Wait until no edit is open (`beginEdit()` gives a token that whoever shows a text, a crop or a field holds) and none is queued or computed. A sync never ends the user's typing.
   From step 4 until the version is in place, `beginEdit()` throws `syncing`, or, once a try has failed, `syncStuck` with the reason.
2. With the turn for the folder: save; look for changes from outside; compare the state revision of the files with `basedOn`.
3. Check the version: its paths, its `bookId`, that it gives the state revision it says, that the volume can hold its names, that there is room, that the rules accept it, and that no file it replaces or removes, nor its folder, is locked or without permission (`notWritable`
   with the path in the book). Check and flush every staged file, and copy the resources beside their places.
4. With the turn for edits too: look again that nobody edits, that no edit came and that no file's stamp changed (else back to 1). Write `sync/pull-plan.json`, and then
   the sign, `.imageflow-sync-unfinished.json`, into the book folder.
5. **The marker:** `sync/sync.json` gets `pull`.
6. Rename the resources into place; save the documents with the save journal (texts, `photos.json`, `project.json`, then texts that go); remove the resources that go.
7. Read every file of the plan again. Each must have the digest of the version, or 6 is done once more. Flush.
8. In a folder that was moved to another disk, `home.json` names the new place. Then `sync/sync.json` gets `lastSynced` and loses `pull`, in one rename. Then the marker's digest is
   noted in `sync/pull-ended.json`, the sign goes, then the plan and `sync/staged/`, and the new revision is published.

**The folder without its state.** The marker is in the state on this Mac, which a book folder can leave behind. The sign (`PullSign`) goes with it, and has the digest of every file of the plan before and after. A folder with a
sign opens, for editing or reading, only if that is safe:

| The folder with the sign | Opening it for editing |
| --- | --- |
| is where the pull was begun | the pull is finished |
| was moved to another disk, and the old folder is gone | the pull is finished there, and the state is that folder's from then on |
| the state is here, but it cannot be told whether the old folder is gone (its disk is not connected, or is exFAT or FAT), and there are some files of each version | `unfinishedSyncElsewhere` with the old place, until the user says that the book was moved: `open(…, finishingSyncHere: true)` |
| is a copy beside the original, or is on another Mac: no file was changed yet, or every one was | it opens as any copy or unknown book does, and the sign goes |
| the same, but with some files of each version | `unfinishedSync`, whatever is tried here. The Mac that began can finish its folder. Nothing is changed in this one |
| no marker is in the state, which has the plan, or the sign's marker among the last 32 that have ended | left over from a pull that never began or has ended, or the sign alone was brought back by a backup or another Mac. However the files were edited since, the book opens and the sign goes. The same if the folder was moved and the old one is gone |
| the sign's marker is among those that have ended, but every file is as before the pull, as after it or missing (cut off between two renames), with some of both | the mixture itself was brought back, by a backup or as a copy made during the pull: `unfinishedSync`. Only where the pull was given up is that mixture the user's book, and it opens |
| a folder or a link has the sign's name | it is no sign and stays. The book opens. A pull is refused (`notWritable` with the name) before its marker |

An open session looks for the sign, too, before it takes in what is in the folder or copies it. One that was left over it takes away before each save, with each look and when it closes: with an edit beside it the
folder would look like a mixture on a Mac that knows no better.

**Two explicit calls** are for what no Mac can decide. The app offers them; nothing does either by itself.

- `BookSession.open(…, finishingSyncHere: true)`, after `unfinishedSyncElsewhere`. It finishes the pull in this folder and makes the state its own (`home.json`, right before the marker goes). *Tell the user before:* only if they moved
  the book; if this is a copy, the original, when its disk is back, is the one without its state, does not finish by itself, and is refused. If the original is there, the call changes nothing (`unfinishedSync`).
  A file that the first attempt had moved aside stays in the book folder under its hidden name (`.imageflow-…`), without a notice: the name was written down with the old place.
- `BookSession.copyUnfinished(_:to:locations:)`, the last resort where the state is lost. It writes the files as they are into a new book where nothing is yet, with a new `bookId` and no sync record, and only reads the folder. It also copies
  the files the pull had moved aside, and returns them. *Tell the user before:* pages, texts and template may be of two versions and not fit together; the whole version is still in the sync, for another Mac or a fresh download; the original
  stays; the copy does not sync until they start it, and then as another book.

**What cannot be had cheaply.** (Known, and left so.) A whole folder that was moved to another disk after the marker was written and before any file changed, while the old disk is away, opens as a separate book, and cannot get its sync state back. The sign of another Mac's pull that finishing a pull of Electron's replaced with its own is not put back if that is given up later (it takes a run that was cut off, and then staged files that are lost). A copy that leaves hidden files out has no sign, and **shows the mixture**: the manifests have no place for a mark that Electron's strict schema and older versions would accept, and only a digest of
all files would tell. In a folder that two Macs share, the files and the sign arrive in any order: files that come before the sign show a mixture until it arrives, and an open session then stops taking anything in until the sign is gone. In both cases nothing
is lost, as the last synced version stays in the sync, and a sync finds a state revision that is no version's: it is taken for edits of whoever has it. Such a folder is safe only when it is whole on both.

A crash up to 4 leaves the old book. From 5 to 8 the next opening for editing finishes the pull (`PullRun.resume`, before `BookClaim` looks at the book), and reading it only is refused. It is the same work as 6 to 8 and
may itself be cut off anywhere.

**What it relies on**

- *Whether it can be finished is decided before the marker.* The plan and all bytes are on the disk by then, so that finishing needs neither the document core nor the remote.
- *When every file of the plan has its digest, the book has the version's state revision.* Step 3 computed it from just these digests and the files that stay.
- *The plan belongs to one marker,* by the SHA-256 of the bytes of `pull`. A plan left alone means nothing, and a marker in this store's own state without its plan is never guessed at: `unfinishedSync`.
- *What is in the way is never replaced after a look.* It is moved aside under a name nobody sweeps and then looked at. Only what the pull began with, or its own file, is deleted; what another program wrote is kept in the
  book folder and reported (`BookNotice.kept`), also when it was written after a crash.
  Its name is written down in the state (`sync/pull-kept.json`) before it gets it, until an opening that succeeded has reported it.
- *A file is moved only when its successor is in hand,* and nothing is touched before every file that is still to come was found whole and the marker is on the disk.
- *Missing is not deleted.* A text or file goes only if the version no longer refers to it. One it refers to without having it stays as it is here.
  A local file that cannot be read stops the pull.
- *What is derived does not hold it up:* `assets-meta.json` gets the new facts if it can.
- *The sign says less than the state.* What this Mac's state knows of a pull counts before what the files look like, but only for the folder it is the state of: a copy beside the original may have been made in the middle.
- *That a pull has ended says nothing of a folder that is just what the pull was cut off in.* So the files are compared before a sign counts as left over from an ended pull. A pull that was given up is noted as such (`given up: ` before its marker in `pull-ended.json`).
- *Typing begins on the new text.* The session has the new documents before `beginEdit()` works again.
- *While a pull is unfinished the folder is neither version.* So the session does not look at it, save, copy or edit before it is finished.

**The marker** is Electron's `pull`, member for member. Its schema is strict, so what the store needs besides is in the plan. The rest of `sync.json` stays byte for byte.

**Undo.** A pull is no step of Undo, and Revert to Last Opened does not take it back. Steps are forgotten as after a change from outside: those that touched a document it changed, and what is only reached through them.

**Limits.** A version is refused if a folder of texts only changes the case of its name, if a text is over 5 MB or a file in `files/` over 20 MB, or if a name is one that a book ignores. If a staged file is lost after the marker, the book opens
only when it is staged again. Behind a save that hangs, being cancelled takes effect only when that ends.

## A pull that Electron left unfinished

A marker without a plan, in Electron's own state folder of the book (`persistence/<key>`), is a pull that 1.0 was cut off in. `ElectronPull` ends it when the book is opened for editing, before `BookClaim` takes the record over: forward, with the
same `PullRun`, or by giving it up as `abandonPull` does. Either way the book opens. The rules of the book read the staged snapshot (`BookRules.stagedStates`); with rules that do not, the book is refused as before.

| What 1.0 left | What happens |
| --- | --- |
| staged files and no marker | nothing: the pull never began. The files stay in Electron's folder |
| the marker, whatever of the pull is done: template partly pruned, files partly placed, stale originals gone or not, its save journal there and half applied, manifests saved, facts written | finished: the plan has what is still missing. `sync.json` gets `lastSynced` and loses `pull` and `abandoned`; everything else in it stays byte for byte (`remoteId`, `enabled`, `startWith`, `copiedFrom`) |
| the marker without `sync-marks.json`, or with one that names another record | the same, and the marks count as not synced, as in Electron |
| no marker any more, marks and staged files not cleaned up; or `abandoned` written | it had ended. The record is taken over |
| the staged snapshot or a file still needed is missing or damaged; the version does not give its state revision; a folder or link is where one of its files goes | given up: `pull` and `lastSynced` go, `abandoned` says why, with `atOpen` and the state revision of the book as it was left. The next sync takes the book for this Mac's own version and keeps both |

**Stricter than Electron,** which gives the pull up on any error:

- What may be better tomorrow keeps the marker, and the book is refused with the reason (`syncStuck`): a locked file, by name; a full disk or one that fails; a snapshot, a marker or a `sync.json` (`version` other than 1) of a newer version of the app; `project.json` or `photos.json` here damaged (Electron
  does not open the book then either, and has given the pull up).
- A file somebody wrote after the marker, by its change time against that of `sync.json` (on HFS+, exFAT and FAT also within the two seconds before, which they cannot tell), is kept beside the book and reported. So is a link in the template that goes. Electron replaces and deletes them.
- What cannot be finished is known before a file is touched, where Electron writes until it fails.

**What it relies on,** besides the above:

- *Only one writes to the folder.* The lock of the store's own state of the book, if there is one, is held from before Electron's save is finished until the pull has ended: a book that is open here is refused (`alreadyOpen`).
- *What cannot be written at the end is refused at the start.* The version of `sync.json` is read before anything is changed, and the room for all files, documents and the journal is there before the sign is written.
- *No staging file goes that some state knows of.* Before the journal's recovery sweeps with only this pull's folder in view, the files that any state on this Mac is in doubt of are kept and reported.
- *Only a sign that is known goes.* One of another Mac's pull stays when this pull is given up, and the folder is then refused for it.

**A folder that was moved to another disk** after the sign was written. The sign names the marker, and the marker is found in Electron's record under the old key (`ElectronPull.begun`). Where the old folder was is in `home.json` of `electron-pull-<key>/`, written before the sign.
If the old folder is there, this one is a copy: `unfinishedSync`. If that cannot be told, `unfinishedSyncElsewhere` until the user says so (`finishingSyncHere: true`). If it is gone, all that is known goes to the new key (`ElectronPull.follow`), and the pull is ended as if it had begun there:
1. `electron-pull-<key>/` is renamed. 2. The `home.json` of the store's own state of the book, if there is one, names the new place. 3. The new key is noted as taken over, if the old one was. 4. Electron's `persistence/<key>` is renamed.
*A crash in between:* until 4 the record is found under the old key, and each step that is done already is passed over. If Electron has a record under the new key too, because 1.0 opened the folder there, nothing is moved and that record leads: its unfinished pull is ended, a folder that is whole opens, and a mixture stays refused (`copyUnfinished` is the way out).
Electron's record and `electron-pull-<key>/` under the old key then stay for good. They are looked up only by a sign with their marker, so they do nothing to a folder without one. If `electron-pull-<key>/` had its new name already, its plan counts for nothing there: it is of the old record. The approvals of a book
that was never open in this app stay under the old key, as in Electron, so the user is asked again.

*Not found:* a folder that was moved before this app wrote its sign. Without one it cannot be told from an older or an edited copy of the book, and finishing would write over that. It opens as an unknown book, with the question of where its sync is.

Different too: the history has no line for the pull, a folder of the template that is empty now may stay, and a version that changes only the case of a folder of texts is given up.

**What is written,** each on the disk before the next. The marker, the record and `sync/staged/` stay in Electron's folder, so that until the end 1.0 could finish it, too. The store's own files are in `<books>/electron-pull-<key>/`,
since the lock and the journal would have the names of Electron's.

1. Electron's unfinished save is finished. 2. The version's manifests, by digest, into Electron's `sync/staged/`. *A crash up to here: planned anew.*
3. `sync/pull-plan.json`. 4. The sign, which says that the folder is a mixture already (`startsMixed`). 5. Files, read-back, flush, facts, as steps 6 and 7 above. *A crash in these: plan and marker lead the next opening on.*
6. Electron's `sync.json`, in one rename; its marker's digest into `pull-ended.json`; then the sign, the plan and `sync/staged/` go. *A crash after the rename: the pull has ended, and the next opening tidies up.*
7. When the book is open, the digest is noted in its own state, and the folder of step 3 goes.

`Tests/EditingTests/Fixtures/electron-pulls.json` has the states that 1.0's code left when it was stopped at its writes, and what it made of each when it opened the book. `ElectronPullTests` opens each, and compares;
without `IMAGEFLOW_FULL_TESTS=1` one of three of the stops. The script that wrote them ran the code of `desktop/`, and is in the history (`a9efa416`).

Giving up: files that a run had moved aside go back or are kept; if the book was taken over before, `abandoned` goes into the store's own `sync.json` *first*, and then into Electron's, each in one rename. *A crash between the two:* Electron's marker is still there and it is given up again.
The other way round the store's `lastSynced` would make the mixture look like edits of that version. A book that was taken over before and whose pull is finished keeps the store's older `lastSynced`: a merge from there finds the same changes on both sides.

No test covers these any more: they were compared with what 1.0 itself made of each state, when this was written.

## What is known of the pictures

`assets-meta.json` is derived (ADR 0010), so it is no document of the book: `record(pictureFacts:)` writes it outside the journal, the
revision, Undo and what counts as unsaved, and a look at the folder does not read it, so neither the session's own write nor
another program's is a change from outside. A write takes its turn among the saves, but no save waits on its outcome:

- The file is read again right before each write, and only the entries of the pictures just learned of are replaced, whole. All
  others stay, as do keys this version does not know. If another program replaces the file meanwhile, that is read first.
- A file of a newer version is never written over. A damaged one begins anew.
- What could not be written is tried again with the next facts and after the next save. What is left when the book closes is
  dropped; the next launch asks the library again.

An entry carries the revision its preview was read at, so an old one cannot hide an edit: the provider compares it with the
library at each launch.

## Under an `NSDocument`

`BookDocument` in `Sources/App` is this class. Its data is the session, and it never lets AppKit write the package:
AppKit's own `writeSafely` replaces the whole folder. For the full save, file-coordination, close, and termination contract between `BookDocument` and `BookSession`, see [the document save contract](../document-save-contract.md).

| `NSDocument` | does |
|---|---|
| opening | open the `BookSession` first (it is asynchronous), then make the document with it and call `setPresenter(BookPresenter(document))`. `read(from:ofType:)` does nothing then |
| `autosavesInPlace` | true; `preservesVersions` false (below) |
| `save(to:ofType:for:completionHandler:)` | for `.saveOperation` and `.autosaveInPlaceOperation`: `session.save()`, then `fileModificationDate` from what it returns (`BookSaved.folderModified`); not `super`. The session also saves by itself, so at each value of the stream `durability` and each `reloaded` take `current.folderModified`. Save As is off |
| `writeSafely(to:ofType:for:)` | is not reached. It could call the store too, but would block the main thread while it does |
| `move(to:)`, and Rename and Move To in the title bar | `super`, then `session.moved(to:)` when it is done |
| `presentedItemDidMove(to:)` | `super`, then `session.moved(to:)` |
| `presentedItemDidChange`, `presentedSubitemDidChange(at:)` | `session.checkOutside()`, not `super`, which may revert or warn by itself |
| `duplicate()` | off, as it copies the book to `~/Library/Autosave Information` on the startup disk. Duplicate… is `duplicateBook(_:)`: `session.copy(to:changing:)` to the place the user chooses, then open that |
| `revertToSaved(_:)`, `revert(toContentsOf:ofType:)` | off. Revert To is `revertToDisk(_:)` and `revertToOpened(_:)`: `session.revert(to: .saved)`, or `.opened` |
| `undoManager`, `updateChangeCount` | neither is used: the session's history is the Undo. To AppKit the document is never edited, or it would save and ask by itself; the dot is set on the window from the stream `durability` |
| `applicationShouldTerminate` with `.terminateLater` | `BookSession.closeAll(within:)`, which also has the sessions without a document |
| `canClose(withDelegate:…)` | `session.close(within:)`. On `.notSaved(reason)` the window stays and the app asks; "Don't Save" is `session.abandon()` |
| `close()` | only after that |

`setPresenter` matters. The document is a file presenter, which the system asks to save when someone else writes the
folder. If the store wrote as someone else, the document would ask the store to save while it saves, and each would wait
for the other until the store gives up after 30 s.

What cannot be made right:

- A book on another disk is another folder. `moved(to:)` keeps the state, lock and unsaved edits if the old folder is gone and the new one
  holds what the session last read or wrote. If the old disk is only disconnected, or is exFAT or FAT, it throws `mayReturn`: the app asks,
  and calls `moved(to:confirmed:)`. Between the two the session reports `missing`. A book that Finder "moves" to
  another disk while it is open is missing until someone tells the session where it went.
- File coordination is voluntary. Another program that reads the folder without it can see a save of several files half done.
- **Versions.** With them, AppKit keeps the whole package at each version. A copy of a real book (7.6 MB, 240 files) took 60–150 ms per
  version and, on an APFS disk image, 10 MB for the first and at most 2 MB for each later one, as APFS shares unchanged files; with 400 MB of photos added it was
  the same. Bringing a version back took 0.2–15 s and puts a *new folder* in place, which the store would have to follow as
  after a move. On exFAT `NSFileVersion` fails (Cocoa error 512): there are no versions there.

## Tests

`BookTests` (`swift test --package-path mac --filter BookTests`) stops a save at each step and opens what is on disk then. The tests of the
session's own saves move the time themselves (`ManualClock`) and hold a save at any step (`Gate`). `BookFiles.fault` fails single calls of the system. With
`IMAGEFLOW_REAL_BOOK=<book>` it also times a copy of that book. `IMAGEFLOW_BOOK_TEST_FOLDER=<folder>` puts the books
elsewhere, to run it on another kind of volume (exFAT, FAT32, HFS+, case-sensitive APFS); the state stays on the startup disk. In the full run some tests make a
small disk image with `hdiutil`, and are skipped where that fails or hangs. `IMAGEFLOW_BOOK_STRESS=<number>` is how many times another program writes a file beside constant
saves (50 by default, 200 in the full run). Everything a run makes is in one folder `imageflow-book-tests-…`; a small process beside it removes that, and the images in it, however the run ends.

## Books of formats 1 to 7

`BookSchema` reads all formats into one model and writes format 8; `LegacyConversion` (`Sources/BookCore/Schema/`) is the conversion, a function of the two manifests that hands over the paths and identifiers of this Mac separately. A
book of an earlier format is shown, checked, exported and duplicated as it is, and converted before its first edit (`BookSession+Conversion.swift`, ADR 0019).

- **The user decides once per book**, and `home.json` keeps the answer. Until then the session refuses an edit with `conversionUndecided`, after Don't Edit with `conversionDeclined`. `EditQueue.request` has the question asked
  (`BookEditing+Conversion.swift`, `ConversionQuestionView`) and sends the edit once more. No edit waits in the queue for the user. Whoever is not the user passes `asks: false`: agents get `CONVERSION_REQUIRED`.
- **In this order:** the copy for 1.1, if it is wanted; the answer; `locations.json`, flushed; an early history of saves out of `.imageflow/`; both manifests in a save of its own; `.imageflow/` goes. A cut anywhere leaves a book that is
  whole in one format or the other, and `ConversionTests` cuts it at every step. One that fails is undone in memory too, and the next edit tries again without a question.
- **It is no step of Undo.** The steps from before, of *Use the Version on Disk*, are converted with it, and *Revert to Last Opened* leads to the converted book.
- Old manifests that come back, as by Git, are converted with the next edit. A converted book that another program or another Mac puts in place has the locations of the old one taken over first.
- `requires` in `project.json` names what a version must know to edit the book. A name that this version does not know refuses the book as a newer format does. Nothing writes it yet.
- **Sync** converts a book, too, when another Mac has done so: see [Two versions of the sync format](sync.md#two-versions-of-the-sync-format).
