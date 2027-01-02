# Sync

The storage that books sync through, the engine, and when books sync. Part of [How the native app works](index.md). Paths such as `Sources/Book` and `web` are below `mac/`.

## The sync storage

`Sources/Sync` (`ImageFlowSync`) has the storage that books sync through, and the engine
([ADR 0018](../../decisions/0018-native-app-swift-session.md)), with the remote layout of [ADR 0012](../../decisions/0012-sync-backend-and-library.md) as it is. [The scheduler](#when-books-sync)
decides when a book syncs, and [the app](#sync-in-the-app) says through what. The storage imports Foundation, CryptoKit and `ImageFlowBookCore`; only [the engine](#the-sync-engine) in `Engine/` knows an open book. The iCloud store is a library of its own
beside it, `ImageFlowSyncCloudKit` in `Sources/Sync/CloudKit`, so this one builds without CloudKit; a build that takes all of `Sources/Sync` as one module has to leave that folder out.

| | |
| --- | --- |
| `SyncStore` | What a transport has to do: put if absent, get, download, head, list, delete, and what only some can (`features`): batches, copies, a change feed, notifications. An object that is missing, or there already, is an answer; the rest is a `SyncStoreError`. Cancelling the task stops a call. |
| `MemoryStore`, `FolderStore` | For tests and development. `MemoryStore(.likeCloudKit)` has a change feed and batches and no copies, as iCloud. A folder is the same for `FolderStore` and the Electron app's. |
| `SyncRemote` | The layout over a store: commits, blobs, the identity, tombstones, the key index. It checks the digest of every blob it reads or stores. |
| `RemoteRecords.swift` | Reads and writes the records of `ImageFlowBookCore` (`CommitHeader`, `RemoteIdentity`, `BookTombstone`) as they are stored. A snapshot is bytes with a digest here. |
| `RemoteCache` | What is kept of a remote. `FileRemoteCache` keeps it between launches, for iCloud ([below](#what-is-kept-for-the-next-start)); otherwise it is in memory. |

Differences from TypeScript:

- A blob with other bytes than its key names is an error (`damaged`) and never reaches the caller. In TypeScript the engine checks. A preview is named by its original, so its own digest has to be given.
- A sync over a store without a change feed (a folder) lists what it needs each time; there is no one listing kept for the whole sync (`prepareSync`).
- Half an emoji at the end of a title that TypeScript cut is read as U+FFFD.

### iCloud

`CloudKitSyncStore` works with plain CloudKit operations. Zones, record names and fields are those of the Electron app, so each app reads what the other wrote.

| | |
| --- | --- |
| `CloudKitDatabase` | The calls the store needs, answered as CloudKit answers them. `FakeCloudKit` in the tests is one in memory. |
| `SystemCloudKitDatabase` | The real one, and the only file that imports CloudKit. |
| `CloudKitEntitlements` | Whether this process may use CloudKit: on the Mac from its own entitlements, which on an iPad no process can read. There the app says in its Info.plist what it is signed with: `ImageFlowCloudKitContainer`, and `ImageFlowCloudKitEnvironment` (`Production` where it is left out). Only a build signed with the entitlements may have these keys, as nothing can check them. **A `CKContainer` in a process without them ends the process**, so `CloudKitSyncStore.iCloud()` and `SystemCloudKitDatabase.open()` look first and throw `unavailable`. |

- *Account.* `SyncRemote(store, beforeCommit: store.accountCheck(for: user))` with the `userRecordID` that the sync began with. After `accountChanges`, compare `userRecordID`: CloudKit also says so when nothing changed.
- *Retries.* `requestRateLimited`, `zoneBusy`, `serviceUnavailable` and `networkFailure` are sent again, five times in all, after the time CloudKit names. A wait of more than a minute is left to the caller (`retryAfter`).
- *Lost replies.* If a put is retried and finds the object there with the SHA-256 it sent, it answers `created`. The Electron app answers that it existed.
- *Pushes.* `subscribe()` saves the subscription. The app has to register for remote notifications and ask `CloudKitSyncStore.isNotification`.
- *Downloads* are checked against the record's SHA-256 before they replace the file. `get` is not checked; `SyncRemote` checks blobs, and skips a commit that is not whole.

- *Limits.* CloudKit takes 400 records in a request. A larger batch is `declined`, as is one that CloudKit itself finds too large (`limitExceeded`), and `SyncRemote` halves it.
- *Writes to a zone go one after the other.* Each takes over half a second, whatever is in it and however many are sent at once. So what is small goes in batches of up to 50 objects and 1 MB, one batch at a time: the files of a book, and its
  previews (`SyncRemote.putPreviews`). Reads are not held up like that: previews, files and originals come down six at a time.
- *Cancelling.* An upload that is cancelled at its very end may be there, whole, although the call says that it was cancelled.

`swift test` never reaches the real CloudKit. [`node mac/checks/icloud.mjs`](../icloud-sync-test.md#the-automated-check) runs `ICloudTests.swift` with it, in the Development environment.

### What is kept for the next start

`FileRemoteCache` keeps two files for each book in `sync-index/<remote>` of the `--user-data` folder: `<book>.index.json`, the key index with the change token it goes with, and `<book>.commits.json`, the commits as they were read. So a start
asks iCloud only for what changed since the last one, and reads no commit twice. Only stores with a change feed have an index: a folder is listed each time, and nothing is kept of it.

A file begins with the SHA-256 of the rest and names its format (`version`), remote, account and book. One that is missing or damaged, or of another format, remote, account or book, does not count: the book is listed in full, and the file made anew. The same
goes for a token that iCloud no longer takes, which is also its answer when the zone was deleted and made again. When the zone is gone, or the book was deleted from sync here, both files of the book go, and the files of another remote go when this one is first written to. The folder can be deleted at any time. Older builds and the Electron app do not look at it.

An index that was kept is as old as the last launch. *Nothing is decided by it alone*:

| Who asks the index | Why an old one does no harm |
| --- | --- |
| The commits of a book, its objects, what it takes up (`commits`, `objects`, `usage`) | The kept index is first joined with what the feed has since its token. If the feed cannot be asked, the call fails, and nobody sees the index. |
| Whether a file, a preview or a cover need not be sent (`lists`), which originals are there (`listed`) | Says no until this launch has asked the feed, as each step of a sync does first. A no costs a request to store what is there already, which changes nothing. |
| Previews that are listed (`putPreviews`) | They are read back. One that is gone is sent. |
| Whether a book may have a tombstone (`mayHaveTombstone`) | It uses only what this launch found within the last five seconds. |
| Clean Up | Forgets the index of every book before it plans and again before it deletes. The objects are listed from the store besides, and a book is left alone if a commit is listed that could not be read. |
| Delete from Sync | The warning compares the commits with a listing of the store, and the deletion deletes what such a listing has. |
| What this Mac has just stored (`noteStored`) | Counts at once, and is kept for the next start only when the feed has it, too. |

A kept commit is used only while the index has it with the same size and time, and its file is whole.

### Tests of the storage

`npm run test:mac:unit -- -only-testing:SyncTests`. `StoreConformance.swift` is the contract of a store: a new store subclasses it.

## The sync engine

`SyncEngine` (`Sources/Sync/Engine`) syncs one open book with one remote, whenever it is asked to. It sees a `BookSession`, a `SyncRemote` over any `SyncStore`,
and the app's pictures through `SyncPictures`; it knows neither AppKit nor CloudKit nor a schedule. [The scheduler](#when-books-sync) runs it.

| Call | |
| --- | --- |
| `sync()` | Sends, takes in, or joins what both sides changed. Conflicts change nothing: the outcome is `diverged`, with both values of each, both titles and dates, and the Macs as far as they are known. |
| `start()`, `stop()` | The book syncs on this Mac from now on, or no longer. A book that has a history with another remote is not started here (`off(.otherRemote)`). |
| `resolve(id, choices:, keepingCopy:)` | Joins with the choice for each conflict, or one side for all. |
| `keepBoth(id, goingOnWith:)` | This Mac's version becomes a book of its own beside this one, `<Book> (Conflict <date>).imageflow`, and this book the one of the remote. If the remote has others besides, they are joined with that one, or the outcome is a divergence about them. One that no merge can join with it (another template) becomes a book of its own beside this one, too. |
| `openNotice()`, `openNoticeWasShown()` | A pull that was given up when the book was opened (`abandoned` with `atOpen`), to tell the user once. |
| `fetchOriginals(of:)` | Downloads originals this Mac lacks, of some photos or of the whole book, and says which have not arrived on the remote, and which Mac has them. |
| `deleteFromRemote()` | Deletes the book from sync for every Mac. The books on the Macs stay. |
| `BookDownload.download(id, to:)` | Makes a book of one that is only on the remote. `SyncRemote.library()` lists them, `cover(of:)` and `mac(of:)` say more of each. |
| `ClosedBookSyncs` | Syncs books without a window: one that closed before its last version was sent. |
| `SyncRemote.planCleanUp()`, `cleanUp(plan)` | What nothing on the remote needs any more, and its deletion. |
| `status`, `statuses()` | Whether it runs, how far the originals are (`originals`), the last outcome, the last error, and `needsUpdate` when a newer ImageFlow writes to this remote. |
| `SyncRepair.after(error)`, `fetchLostFiles` | What can be offered for a book that does not open as a sync was cut off, best first. |

A divergence has an ID, made of the versions on the remote, the state of the book here and the version last synced. `resolve` and `keepBoth` act on just that one; if anything changed since, they do nothing and answer with the divergence as it is now.

**How it goes.** In steps (`SyncEngine.step`), at most ten. Each saves the book and reads it from the disk, lists the commits, decides (`SyncDecision`) and does one thing. So an edit or another Mac's push in between is seen by the next step, and
a sync that was cut off anywhere is gone on with by the next. A book that never comes to rest ends as `neverAtRest`, with nothing lost on either side.

**What must hold**

- *A commit names as its parents only versions that it has in it, or that were kept as a copy.* A version nobody chose stays one of the latest on the remote until somebody joins it or, where no merge is possible, keeps both. So nothing another
  Mac sent falls out of the book unseen.
- *A merge of several versions is made of what is on the remote and nothing else, and its commit is named by what is in it.* No clock, no name of a Mac and nothing that only one Mac knows gets into it. So Macs that join the same versions at the same time
  send one and the same commit, as do those that decide a conflict alike. None has to wait for another, and versions do not pile up.
- *This Mac's version gives way only when it is elsewhere:* in the version that replaces it, in the merge, or in a conflict copy that was flushed, read again and found to have the same state revision. That it is on the remote as *another* version is not
  enough. And `takeIn` compares the book once more. A copy the user asked for (`keepingCopy`) is always made.
- *What a user takes back does not return by itself.* A merge compares both sides with what they began with. When several versions are the latest both have, as after two Macs joined the same ones and decided differently, that is the merge of all of
  them, not one. Where that merge has conflicts, it is what every decision leaves as it is, and only what was in dispute has no past: there both sides have the same by now, or it is a conflict (`agreement`). The order of a list is the exception:
  after two different decisions about it one of them holds. Only versions without any common past are compared with an empty book.
- *A file that cannot be read stops the sync* (`SnapshotRefused.unreadable`). One the book refers to and that is gone comes back from the version last synced, as nobody removed it from the book.
- *A pull that was given up is never a version to begin with.* Without `lastSynced` nothing is merged: the book counts as this Mac's own version and both are kept. Only if it still has the state it was given up in is it replaced without a copy.
- *A template without a file is no edit* while the version last synced has one: `templateMissing`, and nothing is sent. A single file that is gone is an edit.
- *Versions that only look like several are left alone:* while a commit names a parent that has not arrived, and that may be what lies between them, the outcome is `remoteBehind`. *If that commit is lost for good*, in a store that was damaged or put back from a backup in part, every Mac stays at `remoteBehind`, and there
  is no way out in the app yet: nothing tells a late commit from a lost one. The books stay whole on each Mac, and nothing is sent. The way out is by hand: duplicate the book with the latest state, and sync that.
- *A remote that lacks the version last synced gets nothing* (`remoteBehind`), nor does one with a newer format, a deleted book, or another identity.

### Two versions of the sync format

A book in format 8 syncs in version 3 of the sync format, one of formats 1 to 7 in version 2, which ImageFlow 1.1 reads and writes ([ADR 0020](../../decisions/0020-sync-format-3.md)). `SyncVersion` says which rule applies. Version 2 is frozen: its
fixtures are its specification, and it gets no feature.

| | Version 2 | Version 3 |
| --- | --- | --- |
| Commit header | IDs in either case, any fraction of a second, a title of 400 UTF-16 units | IDs in lower case, milliseconds, a title of 400 characters, `bookFormat`; refused unless its bytes are the canonical form (RFC 8785) and a line feed |
| Snapshot | `StateBlob` version 1: the manifests with linked paths cut to file names (`PortableManifests`) | version 2: the manifests as they are, which must be a valid book |
| Revision | `StateRevision.inVersion2`, with the lowest format number; `ofBetaMerge` as 1.0.0-beta.32 wrote it into merges, only to compare with | `inVersion3`, without the format number and without the names of sources |

- *A book is compared with a commit by the rule of that commit's version* (`SyncState.isNamed(by:)`). So a conversion alone is no edit, and nothing is sent for it.
- *One commit of version 3 makes the book's history a converted one.* From then on this Mac makes no version 2 commit of the book. A merge converts its base and every side first, so all Macs that join the same versions make the same commit, whichever of them converted first.
- *A book of an earlier format that has nothing of its own is converted by the pull*, without a question. `BookSession.take` writes `locations.json` and that the user is to be told before the marker, and the version replaces the manifests as in any pull. So a cut leaves the old book with the
  same locations, or the new one.
- *One with changes of its own is not touched*: the outcome is `convertedElsewhere`, until the user has answered (`BookEditing.convertForSync`). Not Now writes nothing.
- *A book on the remote whose latest version is of version 2 is downloaded as it is*, and asked about before its first edit.

`FormatTransitionTests` has a test for each case, the other sync tests have books of format 8, of which `LegacyFormatTests` runs the engine's again with books of format 3, and `SyncVersionTests` has the fixtures.

### What is written, in which order

**A push**

| | Written | If it ends here |
| --- | --- | --- |
| 1 | The files the remote lacks, and the previews, under their digests, in batches that are stored whole or not at all | No commit refers to them. The next push finds them and sends only the others, or a clean-up takes them away. Of a preview that is there already, the bytes are read back, and the version names those. |
| 2 | `sync/push.json` in the book's state: the commit, its snapshot, and the record of 4 | The next sync looks for that commit. It is not there, so the very same one is sent, if the remote is as it was and still has the files, the previews and the cover that it names. Else an ordinary push or merge follows. |
| 3 | The snapshot and then the commit (one batch where the store has batches) | The next sync finds the commit and only does 4. The same when the reply was lost. No second version comes of it. |
| 4 | `sync.json`: `lastSynced`, without `abandoned` | The note names an older version than `lastSynced` and is dropped. |
| 5 | The note goes; then missing previews are fetched | The next sync fetches them. |
| 6 | The originals, outside the turn of the sync, so that the next edit does not wait for them | See below. |

If the commit of 3 arrives only after another push or merge, it is one more version, whose edits the book has already, and is joined without a conflict.

**A pull** writes nothing but `sync/staged/` before `BookSession.takeIn`, whose steps are [above](book-store.md#taking-in-a-synced-version). Cut off before the marker, the book is the old one and the next sync begins again with the files that are staged; after it, the
session or the next opening finishes. If a staged file is lost then, the next sync, or `fetchLostFiles` for a book that does not open, gets it again. The manifests are on no remote and are made again from the snapshot; only the same bytes count. Those of a *merge*
may be nowhere else: then `copyUnfinished` is what is left.

**A merge with one version** of the remote is taken in first and sent afterwards, by an ordinary push. `lastSynced` is the remote's version then, and the merge an edit after it. *A crash in between:* the next sync pushes.

**A merge of several versions** is sent first and taken in afterwards, since no single one of them says what the book would have. The book stays as it is up to step 6. Whether the versions can be joined is known before anything is sent.

| | Written | If it ends here |
| --- | --- | --- |
| 1 | `sync/staged/`: the files of the merge; the conflict copy, if one was asked for | Nothing has changed. The copy stays; a second may come of the next try. |
| 2 | This Mac's edits, if it has some, as a version of their own after the one last synced: the push above, all its steps, with `lastSynced`. Then the commits are listed again | One more version on the remote, and the next sync joins them all. A choice the user made is asked for again. |
| 3 | The texts that were joined | No commit refers to them. |
| 4 | `sync/push.json` with the merge, without a record for `sync.json` | The next sync sends the very same merge, with the choices in it, if the remote has the same versions still. Else it joins anew. If the user decides again instead (`resolve`, `keepBoth`), the note is dropped, and only the new decision counts. |
| 5 | The snapshot and the commit, which follows every version it has in it; the note goes | The next sync takes the merge in, as one that follows its own version. The same when the reply was lost, or another Mac was first with this commit. |
| 6 | `takeIn`, with `lastSynced` the merge | As for any pull. |

An edit the user makes anywhere in between is one after `lastSynced`, which is just what the book had when they made it. So it is joined with the merge, or is a conflict, and is never undone silently.

**Keep both:** the chosen version of the remote is staged and checked, then the copy is made and compared, then the version is taken in, and `lastSynced` is that one alone. *A crash after the copy:* the book is as it was, and is asked about again; a second copy may come of it.
Then the others of the remote are joined with it as above. If that is not possible, each of them is written beside the book as a book of its own, with the originals that this Mac or the remote has, flushed, read again and compared; only when all are there, a
commit with the chosen version's snapshot follows them all (steps 4 to 6). *A crash before that commit's note:* the versions are all still on the remote, and are asked about again; second copies may come of it. *After it:* the next sync sends the commit.
The template of such a copy is one the user has to allow, as for any book from elsewhere. An original that has not arrived on the remote is not in the copy, which does not sync and so never gets it: the previews are fetched before the commit, and
the outcome names the photos (`missingInCopies`). The Mac that sent the version still has them.

**Originals.** Nothing about them is written down. What is to be sent or fetched is seen each time from the snapshot last synced, a listing of the remote and the files of the book, so any cut is gone on with by the next sync.

*Sending* (after each sync): the first original alone, then six at a time, each compared with its digest by the store. An error about one goes on with the others; a full store, a lost network or a deleted book ends it, and the outcome counts what is left.
An older version than the one named is not sent. The listing is made anew each time, so what a clean-up removed goes up again; so do the previews and the cover that the latest version names, if this Mac has the very same. If it has others in their place, as pictures drawn again have other bytes, it notes that in memory, and the next sync sends a version that names its own. While one sync sends, another only counts what is left: whoever sees `originalsLeft` syncs again.

*A duplicate.* The originals of a copy have keys of their own, but the remote has them already, under the book it was made from. The copy's `copiedFrom` names that book, its remote, and the originals that were last synced there. While the copy syncs with
that same remote, its first version also names those that are not on this Mac, if they are the ones its facts are of, and `moveOriginals` has the store copy them. The store compares the copy with its digest. If that is wrong, or the store cannot copy (iCloud), a file that is here is uploaded, and one that is not is downloaded from the
one book and uploaded to the other. One that the other book does not have (yet) waits for a later sync; it does not count as left, as this Mac has nothing to send. When all are there, `copiedFrom` goes; if that is cut off, the next sync finds them there.

*If that sync is cut off* after it has stored its preview and before its commit, the latest version names other bytes than there are. A Mac that needs this preview goes without, counts it in `previewsLeft` and syncs on; *keep both* makes its copy without it.
A Mac that has the picture finds it: it reads the previews that were stored after the version it had when it looked last, and its next version names what is there. **What remains:** until such a Mac syncs, the others lack the preview. One that gets the original only later, or that ends in the moment
between taking in a version and looking, does not look back; if no other does, it stays so. The original is not affected, and `fetchOriginals` gets it.

*Fetching*

| | Written | If it ends here |
| --- | --- | --- |
| 1 | `sync/originals/<digest>` in the book's state, under another name until the digest was compared | The book is as it was. What is whole is used by the next try, the rest is removed. |
| 2 | If an older version is at the place: that goes to the remote, unless it is there | It stays in the book, and the history on the remote has it. |
| 3 | A copy in the book's folder, `.imageflow-write-….tmp`, compared and flushed | The next opening removes it. |
| 4 | With an older version there: that is renamed to `.imageflow-write-kept-….tmp`, and compared under that name | There is no file at the place, and the next fetch puts the new one there. The old one stays hidden in the folder, and is never removed by itself. |
| 5 | The copy gets its name, which is never taken from another file; the folder is flushed; the old one goes | The photo has the new version. |
| 6 | `localDigests` in `sync.json`, unless it was changed for the photo since the fetch began, as by an export that has synced; if it cannot be written, right at the start of the next sync | The file is the one last synced, so it counts as no edit, and the next sync that finds nothing else to do writes it down. **What remains:** if the user puts the older file back before that sync, it counts as the older version and is replaced once more; it is on the remote. |

A file is replaced only if it has exactly the digest this Mac last synced for the photo, a version of the book names that digest, and the snapshot last synced names another. A pull or a merge records the digest of a file only if the facts of the book, the record before, the version last synced or the new one have it, so one that the app has not looked at yet is not taken for a synced one.
If the record has a digest that no version names, it is wrong: the entry is removed, and the file counts as an edit and goes up. While any version of the book cannot be read, that one may name it; then the file only stays. Any other file is this Mac's own, stays, and goes up with the next sync. If it changes between the look and the rename, step 4 sees it and puts it back.
If both Macs exported one, the later sync goes on with its own, and the other's stays on the remote as part of the history. Every sync replaces older versions; originals that are not here at all are fetched only when asked for.

**Downloading a book**

| | Written | If it ends here |
| --- | --- | --- |
| 1 | The files, each under its digest, in the `staging` folder the app names | No book. The next try uses what is whole. |
| 2 | `.imageflow-create-…`, a hidden folder beside the place, still empty | No book. An empty hidden folder may stay. |
| 3 | The state of the book: its sync record (`lastSynced` is the version), the trust in its template, and `home.json` with `creating` | No book. The next opening of any book, or the next download, removes the state and the hidden folder. |
| 4 | The files, the facts and the manifests in the hidden folder, flushed, read again, and compared with the revision that the commit names | The same. |
| 5 | The hidden folder gets the name of the book, which is never taken from anything | The whole book, which syncs. |
| 6 | `home.json` without `creating`; the staging goes | The next opening does the first. |

Refused are a name that is taken, a book deleted from sync, and one this Mac has (`BookError.stillThere` says where, also after a move; `mayReturn` when its disk is not connected). State of a book whose folder is gone is set aside, not removed.

**Copies of linked texts and files** (`mirror/`) go up with the snapshot that names them. They come down once the book has synced, and with every sync that finds nothing else to do: each that another Mac read later than this one, if this Mac has looked for the original and cannot read it.
One that was not looked for yet, as when the book has just been opened, waits for the next sync: what is then read here would else count as later than the copy that was taken.
They change no revision and are nothing to undo.

| | Written | If it ends here |
| --- | --- | --- |
| 1 | The copy, whole, in place of the old one (`mirror/texts/<id>.md`, `mirror/files/<id><ext>`) | The index names other bytes than the file has, so there is no copy, and never a wrong one. The next sync sees that, and gets it again. An old one with another ending is still there and still counts. |
| 2 | `mirror.json`, with the entry as the other Mac wrote it | The new copy counts. An old file with another ending may stay. |

One that has not arrived is counted in `copiesLeft`, keeps no book from syncing or being downloaded, and comes with the next sync. A downloaded book has those that had arrived before it has its name; a conflict copy of another Mac's version, which does not sync, gets them before it is a book.

**A cover** is stored before the commit that names it. If it cannot be, the version goes without: the one before is named on. A cover that was made after its version was sent follows in a commit of its own, with the same snapshot. Whether one is due is seen from the commits
alone (the cover named was first named for another state of the book), so after one Mac has sent it no other does, and nothing is written down.

**A closed book** is opened as a `BookSession` like any other and synced by a `SyncEngine`: one writer, the same steps, the same crash points. One at a time, within a limit. A book that is open anywhere is left alone.
**What the app has to do:** `stop` before it opens a book, which waits until the lock is free and reserves the book: no sync of it begins here until the reservation is given to `release`, after the window has closed or the opening has failed. Then `sync`. The book is known by its folder, not its path, so a rename in between changes nothing. Nothing of this is written down.

**Deleting a book:** `sync.json` says that the book does not sync here; then the marker, the commits, the tombstone and the rest on the remote. *A crash after the first:* the book is off and the remote as it was; `start` goes on. *After the marker:* it still is a book. *After some commits:* deleting again finishes it. If nothing was deleted, sync is turned on again.

### Clean-up

`planCleanUp` deletes nothing and returns what would go. `cleanUp` looks at everything once more and deletes only what is in the plan and still may go. It deletes originals, previews and covers, never a commit, a snapshot, a text or a file. One goes only if

1. **no commit of the book names it**, the oldest included,
2. no snapshot names it that was stored within the last week, also one without a commit, as of a push under way,
3. it was stored more than a week ago,
4. no other book names an original that it lacks and this one has.

A book is left alone (`skipped`) in which anything was stored within the last hour, of which a commit, a parent or a needed snapshot is missing or damaged, or which a newer ImageFlow syncs. *Cut off:* a part is gone, and the next plan has the rest. Of a book deleted from sync everything goes but the tombstone.

*What time it is* the store says, not this Mac: `probes/<uuid>` is written, its time read, and removed. It is all that `planCleanUp` writes. *Cut off there:* a small object stays, and a clean-up more than an hour later removes it. Without an answer nothing is cleaned up. On a full remote only what is left of deleted books goes (`skipped` is `full` for the others).
In a folder the times are those of the files, which in one that iCloud Drive or the like syncs come from the Mac that wrote them.

*What is not excluded:* a push that names something old that no version named before, and that the clean-up does not see. A push stores nothing for what it finds on the remote. On the Mac that pushes, the gap is open from the first thing it finds there to the commit; that is long when much is sent in between, or when a push is tried again that had stored everything, since then the rule of the hour sees nothing either.
On the Mac that cleans up, it is open from its last listing of the book to the deletion. The Mac that pushed has the originals, and its next sync sends them again, as it does previews and the cover (see *Sending*). Until then other Macs lack them.

Electron's rules differ, and three are not taken over. It keeps only what the latest versions name, and for a week what was removed from them: then an older version cannot be had back whole, and a Mac that was away for longer loses originals from its next merge.
It counts that week by `createdAt`, which is the clock of the Mac that sent the commit; here no rule uses it. And it takes no notice of commits that cannot be read. The price is that **the originals of photos that were removed from a book stay on the remote as long as the book does.** What is freed is what pushes left behind that were cut off, and deleted books.

### Differences from Electron

- A merge with one version of the remote goes into the book before it goes to the remote. Electron always sends it first. With several versions this app does, too, but sends this Mac's edits as a version of their own before.
- "Keep both" with several versions on the remote drops none. Electron names all of them as parents of the chosen one, and the others are in no book then.
- The commit is written down before it is sent. Electron recognizes a version whose reply was lost by its state, so after another edit it merges with its own.
- Conflicts never have a provisional winner in the book, also not when the user asked for the sync.
- Several versions are joined at once, also when they were just sent. Electron waits up to 15 s for the Mac that sent the last, as its merges have names of their own; one it makes at the same time is one more version, and is joined with the other.
- Versions whose templates are different are kept as separate books, and the chosen one goes on.
- With several versions on the remote and a conflict, each conflict is asked per version.

- An older original is replaced only once it is on the remote. Electron removes it without looking. It also compares the file again after moving it aside.
- The sync record of a downloaded book is there before the book has its name. Electron writes it after; a crash in between leaves a book that does not sync.
- A cover that is out of date is not sent, also when the remote has none. Electron notes which covers it has offered; here nothing is noted.
- Two Macs that each made a preview of the same edit in a library send one (#587). Electron compares the digests, and sends both, one after the other.
- A closed book also joins versions that have no conflict. Electron only sends or takes in.

**Not here:** when to sync ([the scheduler](#when-books-sync)); how much a clean-up could free later; [the template library](documents-and-window.md#sync-of-the-template-library).
An edit in a photo library that is made after a book was downloaded and before the library was first asked is not sent; the next one is. What the library shows then is the first this Mac knows of it, and nothing tells an edit from a library that is
still behind: a Lightroom revision is a hash, without an order. Electron does the same.
A commit does not say which Mac sent it, and the format stays: `SyncDivergence.Version.mac` and `mac(of:)` are known only when the version brought new originals.

One engine per book and session: two would send the same edits twice.

For the scheduler: with `Options.movesOriginals` off, a sync returns once the book is there, and `moveOriginals()` does the rest beside the next syncs. `hasEdits()` compares the book with the version last synced without asking the remote. A `sync()` that meets the divergence it found last
returns it without reading or merging anything again; the ID names all it was made of. `leftError` says why originals were left, as an error and not only as text.

`SyncEngineTests`, `SyncEngineCrashTests`, `SyncOriginalsTests`, `SyncCopiedBookTests`, `BookDownloadTests`, `ClosedBookTests` and `CleanUpTests` have one to four Macs, each with its own session, state and `SyncRemote`, over one store; `WatchedStore` cuts them off at any request.

## When books sync

`Sources/SyncSchedule` (`ImageFlowSyncSchedule`) decides when books sync. The app has one `SyncScheduler`, an actor, for as long as it runs. It carries out what the user asks for too, and says how everything stands, as values. It draws nothing and decides nothing in the user's place,
and imports neither AppKit nor CloudKit nor Network. [The app](#sync-in-the-app) creates it.

| | |
| --- | --- |
| `SyncScheduler` | Open books, closed books, signals, status. `SyncActions.swift` has what the user does. |
| `SyncPlan` | When one book is due: what has happened goes in, `next` comes out. A value without a timer. |
| `SyncClock`, `SyncTiming` | The time, and all numbers below. |
| `BookSyncStatus`, `SyncOverview` | What there is to show. |
| `AppPictures`, `AppPreviews` | `SyncPictures` over `OpenBookPictures`, and over the previews alone for a download. |

### The triggers

| What happens | When it syncs |
| --- | --- |
| The book was opened | at once |
| It came to the front (`becameActive`) | at once, unless its last sync ended less than 5 s ago |
| The Mac woke; the network is back | at once, and what had failed is no longer put off |
| The remote changed | 1 s later; several within that second are one |
| It was saved (heard from the session) | after 8 s without another save, at the latest 60 s after the first |
| An agent has finished | 1.5 s after |
| Nothing | 60 s after the last sync, 15 s for the book in front. With a divergence, a question or a remote that is behind always 60 s. Not while a save waits. |

What comes together is one sync, and there are never two of a book. What comes while one runs leads to one more. After a save, the book is first compared with the version last synced: if it is the same, as after a pull, nothing is asked of the remote.

**After an error** the next try is 30 s later, then 60 s, doubling up to 15 min, or when the store says (`retryAfter`). Only the network, waking and the user end that. A **full** remote is left alone for 15 min, or until the book is saved or comes to the front. **Originals** that were left have the same waits on a count of their own, which edits do not wait for; without room for them they wait for Sync Now or the next opening.
A book that was deleted from sync, needs an update, does not sync here or belongs to another remote rests until the user asks. Without a network nothing is tried but Sync Now. While `BookSession.question` is open, only the session is looked at.

A pull waits in `BookSession.takeIn` while the user is in the middle of an edit, for at most 10 s (`SyncTiming.heldBack`). Then the sync ends without it, as `waitingForUser`: nothing was changed in the book, Sync Now tries again, and so does the scheduler when the user has finished (`userFinished`) and now and then. The user's own edits are not sent before that version is in the book, as a commit has to contain what the remote has.

**Closing:** `willClose` sends what is not sent yet, or waits for a start or a decision of the user's that is under way, and takes at most 5 s. It notes the revision that the remote had whole: only when a sync since the opening got as far as the originals and left none (`SyncEngine.hasSentOriginals`), as an earlier launch may have left some. Otherwise, and if the book is another one when it has closed, it goes on as a closed one.

**Another storage, or none,** ends what runs, also a start. A start that never came to a version binds the book to nothing: it is `off(.neverStarted)` with other storage and can begin there, and goes on with the first one if that comes back. **Quitting:** `shutDown` takes at most 5 s; a commit that is on its way then may arrive or not, and the next sync sees which.

Differences from Electron: a save does not wait longer than 60 s and puts off the poll, which there could send a version every 15 s while the user types; the poll counts from the end of the last sync; nothing is pushed while a pull waits for the user; closed books that failed are tried again when the network is back or the Mac wakes; a full remote is tried again after 15 min.

### The status

`statuses(of:)` for a window and `overviews()` for the app give the present value and then each change; whoever is slow gets the latest. `BookSyncStatus.state` is one of `BookSyncState`, and stays what it was while a sync runs (`isSyncing`):

| | |
| --- | --- |
| `unavailable(reason)` | There is no storage, and the reason the app gave. |
| `off` | `neverStarted`, `stopped`, `otherRemote`, `otherAccount`. |
| `notYetKnown`, `inSync` | With `lastSynced`, and `hasEdits` when something was saved since. |
| `waitingForNetwork`, `failed(text)` | Tried again at `retriesAt`. |
| `waitingForUser` | A version of another Mac waits for what the user has open. |
| `signInNeeded`, `storageFull`, `needsUpdate`, `templateMissing` | The user has to do something elsewhere. |
| `question` | Which book this is. Then `questionAnswered`. |
| `diverged` | The `SyncDivergence`: conflicts with both values, versions with title, date and, where known, Mac. `resolve` or `keepBoth`. |
| `deleted(at)`, `remoteBehind`, `stuck(cause, repairs)` | As the engine says. |

Beside it: the progress of originals sent and fetched, originals and previews left and why, the conflict copies made since the opening, and `notice`, which is shown once. `SyncOverview.summary` is one line for all books.

### Another account

`sync.json` keeps the identity of the remote and, for iCloud, the account (`SyncRecord.account`, written by `.start` and by a download). Another account's storage has an identity of its own, so nothing of the book goes there; with the account the app can also say so, after a launch too: `off(.otherAccount)`, and nothing is asked. A record without an account, such as Electron's, is as before.

### Sync in the app

`AppSync` is there once and owns the scheduler; each open book has a `BookSyncModel`, which decides what is asked, told and remembered. It knows the app as `SyncApp` and the window as `BookSyncWindow`, which the Mac app fills in (`DocumentSyncWindow`): whether the user is at work, which text has the focus, a question, a place to reveal. The list of synced books is `SyncedBooks` in `Sources/UI`, with the app behind `SyncedBooksApp`, `SyncedBooksLibrary` and `SyncedBooksAsking`. What needs no AppKit is in `Sources/SyncSetup`:

| | |
| --- | --- |
| `NativeSettings` (`Sources/Settings`) | `sync` (`{"kind":"folder","path":…}` or `{"kind":"icloud"}`; absent is off) and `formerSync`, the last five storages before, in `preferences.json` in the folder of `--user-data`, where other keys are kept; `syncAutomatically` and `keepOriginals`, which are only there when turned off, in the user's defaults ([0021](../../decisions/0021-what-is-kept-where.md)). |
| `SyncConnection` | The storage of a setting, or why there is none. |
| `SyncWords`, `SyncOffers` | A `BookSyncStatus` as label, tooltip and what a click does; which commands File → Sync offers. |
| `ConflictChoices`, `ConflictWords` | What is chosen for a divergence: a side for each conflict, by name; and what the sheet says. |
| `ConflictNames` (`BookCore/Merge`) | Where a conflict is, as the sheet says it: page numbers and the sidebar's name of a sheet, the template's label of a field or box, an asset's name. A sheet or asset that only another version has is named by that version, and one that none has by its ID. The agents' tool and the merge keep the names of the files (`MergeConflict.location`), as Electron shows them. |
| `ConflictResolver` | Carries out a decision about a divergence, and keeps it while it cannot be. No AppKit: the sheet and the agents' `resolve_sync_conflicts` both decide through it, never at the same time. |
| `SyncQuestion` | What is asked before a book is stopped, deleted from the storage or started anew, and when it does not open. |
| `BookList`, `StorageWords` | The rows of Synced Books; sizes and the clean-up plan in words. |
| `CoverPicture` | The cover of a version: the first sheet's preview, 320 px wide, its right half if that sheet is a spread. |

- **Settings → Sync** has Off and iCloud, and in a development build Folder, which is for tests and development ([ADR 0012](../../decisions/0012-sync-backend-and-library.md)); a release shows Folder only where one is set already. iCloud can be chosen only in a build with the entitlement. A folder inside a book is refused. A folder that is away is never made anew (`FolderStore(isExpected:)`): books say “Sync unavailable” until it is back.
- **A book syncs once File → Sync → Start Syncing is chosen for it.** Before that the user is asked to trust it, as its template runs on the other Macs.
  A new book starts by itself if the user has asked for that and its template is trusted; if the storage is not known yet or away, as soon as it is there, while the book stays open (`BookSyncModel.startOnceItCan`). Electron also remembers that after the book was closed.
- **The status** is at the end of the status bar; a click syncs, opens Settings, or asks what the book waits for. File → Sync has the same and Sync Now, Download Originals and Stop Syncing.
- **The signals:** the window in front, wake, unlock, screens on, the network (only for iCloud), change notifications of iCloud, and the end of an agent's edits.
- **Opening** goes through `AppSync.opening`: `willOpen`, the session, `opened` or `failedToOpen`, with `fetchLostFiles` in between when files of a pull are missing. **Closing** (`ClosingBooks.prepare`): what is being typed is entered, `willClose` sends, and what was typed meanwhile is entered, too, right before the session closes; from there until then the window takes no keys and no clicks. A book that does not sync has nothing to wait for: its text is entered once, and its window is not blocked. Then `closed`, or `closeWasCancelled`. Quitting does so with all books at once, then `shutDown`. A book that was closing already ends that first, and if it stays open the app does, too. While the user is asked about one book the other windows are usable, and what was typed there is entered before the next attempt.
- **Books without a window** (`ClosedBook`) are opened with the same rules, facts and pictures. A launch syncs those in `syncedBooks`.
- **What the user is doing** holds back synced versions (`BookDocument.isUserAtWork`): an export, and in any of its windows typing in the page or in a field, an open editor, a drag in a list. Each calls `BookSyncModel.lookAtWork` where it begins and where it ends, and nothing else has to; while a version is just being put in place nothing can be held back, so whatever comes with that calls it again. A field in which nothing was typed stops doing so after 10 s (`FieldHold`). A text or an editor that is open in the page holds them back until it is closed, as the page does not say whether something in it is not entered yet. Agents and queued edits do so through `EditQueue`.
- **Picture facts:** the session says `.pictureFacts` after a pull that brought some, and `OpenBookPictures.take(facts:)` learns them. The user's own are kept.
- **Which book is this?** For a copy the app answers itself if the storage does not know the book; otherwise it asks: Same Book, Separate Copy or Not Now.
- **App Nap** is kept away while `SyncOverview.isWorking`.

- **Conflicts** (`ConflictSheet`). “Changed on two Macs” opens a sheet on the book's window, as does Sync Now: a side for each conflict, one side for all, a copy of this Mac's version beside the book, or Keep Both. If the book or the remote changes while it is up, it shows what is to be decided now, with what was chosen for the conflicts that are still the same.
  - *One side for all* names every conflict in `byID`. `defaultSide` alone would leave an item that one side has edited and the other deleted.
  - *A decision is kept* (`ConflictResolver`) when the user has something open for longer than `SyncTiming.heldBack`, and is carried out once that is finished; and when the storage does not answer, after the next sync that goes well, at most five times. Choices are applied to a later state of the book only if every conflict there was seen, and both versions still have the same in that place (`MergeConflict.content`, a digest of both sides, with what is in the texts and files that are named there); edits elsewhere in the book do not matter. For a photo, text or file that goes, the whole of `project.json` counts, as all its uses go with it. A conflict that only came up because of another choice is not in the divergence that a sync finds: the engine compares it as it merges with the choices (`MergeChoices.seen`), and if it is about something else, or does not come up any more, nothing is merged. Keep Both holds only for exactly the versions it was chosen for. Else the sheet comes back and says so. Once the book has taken a decision in, it is over, even if the sync fails right after (`BookSyncStatus.decided`). It is in memory only: after closing the book the user is asked again.
  - *Keep Both* with several versions on the remote asks which one to go on with. What that one and the others differ in is asked next.
  - A copy that was made before the sync failed is in `BookSyncStatus.conflictCopies`, and so in the tooltip of the status. If the book was edited after that, the next try makes another, and both are named.
- **A new history** (`SyncScheduler.startAnew`, `SyncEngine.startAnew`). A book that was deleted elsewhere is kept here only (`turnOff`) or synced again, with a new `bookId`, as the remote takes nothing more for the old one (`BookSession.becomeAnotherBook`). A book of other storage or another account starts here with the `bookId` it has. The record is written first (`SyncRecord.Change.startAnew`), then the id: a crash in between leaves a book that finds the deletion again. For a book of other storage the question counts the originals that are not on this Mac (`SyncEngine.missingOriginals`), which would not be in the new history. They can be downloaded first (`fetchMissingOriginals`, which only reads there and replaces no file here) if one of `formerSync` is the storage of the book's record and answers (`SyncConnection.remote`). A book with a pull that was given up starts no history (`SyncEngineError.halfUpdated`).
- **A book that does not open** as a sync was cut off asks in an alert, before there is a window (`BookDocumentController.openOrRepair`): I Moved It Here (`finishingSyncHere`), Try Again, or Open a Copy (`copyUnfinished`), which says what such a copy is.
- **A template that is gone** says so with Sync Again and Show in Finder.
- **Synced Books** (`SyncedBooks`, `SyncedBooksWindow`; Settings, File → Sync, the status' right-click menu) lists the books that sync here (`BookSession.syncing`: the state of each book says that it syncs and which folder it is, so one that was moved while the app was not running is found, and a launch syncs it, too), those of the storage that were stopped here (`BookSession.known`), and those only the storage has. It downloads, stops, and deletes from the storage after a warning. What needs more than one question (Start Syncing, Sync Again, conflicts) opens the book and asks there. Books that are not open are stopped and deleted without a window (`SyncScheduler.withClosed`). Unfinished downloads are in `sync-downloads` of the `--user-data` folder.
- **The warning before a deletion** (`SyncDeletionWarning`, `Sync/Engine/Deletion.swift`) is of the storage as it is when asked: its latest versions that are not in the book here, their originals and those of the last synced version that this Mac lacks, and whether something could not be read, such as a version whose file has not all arrived. If the storage does not answer, there is an error and no question. The deletion looks again, and is refused if more would go than was said (`warningOutdated`); the user is then asked again. A book here that syncs with another storage is left alone, and goes on syncing there.
- **What was agreed to is only done with the storage it was asked for** (`SyncStorageID`, taken by `AppSync.asked()` before the question). Stop, start, start anew, delete and clean up are refused with `changedMeanwhile` if it is another one by then, even the same place chosen anew; starting anew also if the book no longer stands as in the question.
- **An action on a book without a window** that fails leaves its waiting sync as it was. Opening the book waits for the action to end.
- **Clean Up** shows the plan (`CleanUpPlan`) before anything goes. The scheduler leaves out books of this Mac whose last state is not on the remote yet.
- **Sync automatically** off: nothing is asked of the storage or sent to it, at closing and at a launch neither, until the user asks (`SyncPlan.isAutomatic`). **Keep originals on this Mac**: after a sync, those that are missing are downloaded (`SyncScheduler.keepsOriginals`); what another Mac has not sent yet is looked for again at most every 5 minutes. The ✕ beside the progress ends it until the user asks, or opens the book again.

**Not there yet:**

- in Synced Books: what of a book's size is unused and from when, and which of several versions to download (it takes the latest, and the first sync joins the others).
- Known limit: with several remote versions and edits here, a sync that ends as `waitingForUser` has already pushed this Mac's version and the commit that joins them. That is consistent, and the next sync goes on from there.

`SyncSetupTests`, `ConflictResolverTests`, `SyncStartAnewTests` and `SyncOptionsTests` have the logic without the app. The app itself was never run with iCloud: [the test with two Macs](../icloud-sync-test.md#by-hand-with-two-macs) is the owner's, with `node mac/sign.mjs --development`.

`SyncPlanTests` has the times. `SyncSchedulerTests` and `ScheduledClosingTests` have Macs over one store and a time that only the test moves (`ManualTime`); `AppPicturesTests` has the engine with the real picture code.
