# Syncing books between Macs

ImageFlow can keep your books and imported template library in sync between your Macs through **iCloud**. Sync is off until you turn it on in **Settings → Sync**. Imported templates then sync as account-level data; each book also has its own switch, and nothing of a book leaves your Mac before you turn it on. **Set Up Sync…** in the Start window opens the setting.

A Mac with ImageFlow 1.1 goes on syncing a book until you convert it with ImageFlow 1.2, which asks before your first edit ([Books you have converted](#books-you-have-converted)). A version older than what another Mac syncs with asks to be updated instead of syncing.

## Set up sync

Choose **iCloud** in **Settings → Sync**. There is nothing else to set up: the Mac's Apple Account is the sign-in, and your books go into ImageFlow's private storage in your iCloud, which only you can reach. (iCloud sync requires a signed release of ImageFlow.)

- Books count toward your iCloud storage (5 GB on the free plan). The Synced Books window says how much each book uses (see [Storage and Clean Up](#storage-and-clean-up)).
- When your iCloud storage is full, the book itself still syncs as long as it fits; originals that do not fit wait, and the status bar says so with **Manage Storage…**. They upload once there is room.
- macOS keeps a copy of the originals ImageFlow uploads and downloads in iCloud's own cache until it needs the space.
- Signing in with another Apple Account is syncing with another iCloud: books that synced with the first ask before they sync with the second.
- If you delete ImageFlow's data in **System Settings → Apple Account → iCloud → Manage Storage**, every book goes from iCloud, with the record of which books you deleted from sync. Books you had deleted from sync are then treated like any book that synced somewhere else: your Macs ask before they sync them again.

### Which books sync

You turn on each book you want to sync. When you set up sync, the **Synced Books** window opens with the books on this Mac and the books already in your sync; the books on this Mac are switched off, and nothing is uploaded until you turn one on. Open the window again at any time with **Window → Synced Books** (⌃⌘4), **Manage Synced Books…** in **Settings → Sync**, or by right-clicking the sync status in a book's status bar.

- Turn a book on to sync it. It does not have to be open. Turn it off to stop syncing it on this Mac. **File → Sync → Start Syncing** and **Stop Syncing on This Mac…** do the same for the open book.
- A book you make while sync is set up syncs from the start, as does a duplicate of a book that syncs. A book that was on this Mac before never starts by itself.
- The sample book, template previews and books opened read-only do not sync.
- A book you did not make on this Mac syncs only once you trust it: turning it on asks once. **Book → Template → Stop Trusting This Book’s Template…** also stops syncing it on this Mac.

### Syncing by itself

A book that syncs keeps itself current, with **Sync automatically** on in **Settings → Sync** (it is on unless you turn it off):

- When the book opens, when its window comes to the front, when your Mac wakes from sleep or reconnects, and every minute while it is open, it looks for what your other Macs synced and takes it. Looking costs one quick question to iCloud; nothing is downloaded when nothing changed. A change from another Mac also reaches a book that is open in the background right away.
- After you edit, it sends your changes once you have stopped for about 30 seconds, and when you close the book. Changes made by an agent (or to the book's template on disk) go up within a couple of seconds, even while the screen is locked. Closing waits a few seconds at most: what did not go up by then goes up the next time the book syncs. Originals follow in the background.
- It takes changes only when nothing is being edited: while you type in a field, while a text is open in its own editor, while an inline editor is open, while the book exports or an agent changes it, the changes wait and arrive once you are done. Before an agent saves a change to a book with changes to fetch, the book takes them first, so the agent's change does not leave the book changed on two Macs; the agent then looks at the book again before it saves.
- Taking changes from another Mac starts **Undo** over: each Undo step brings back the whole book as it was, so undoing an earlier step would also undo the other Mac's changes. The status bar says so, and **Edit → Undo** reads **Can’t Undo After Sync** until your next edit. Edits you make after that can be undone as usual.
- Editing always comes first: an edit you make while the book syncs by itself is never refused. Sending stops and starts again once you pause. Only when the book is just then taking changes from another Mac does your edit wait a moment, and if it was made on the version before those changes, ImageFlow says so and you make it again.
- Non-conflicting edits on two Macs (different spreads, parameters, template files, or non-overlapping lines in a text) merge automatically. When both Macs change the same setting or file differently, it never decides for you: the status bar shows **Changed on two Macs** (with what collided) and waits for you.
- When the other Macs cannot be reached (offline, iCloud unavailable), the status bar says so and the book tries again later, sooner once the network changes. No dialog interrupts you.
- When your iCloud storage is full, the book itself goes on syncing while it fits; its originals wait until **Sync Now**, or until you open the book again.

**File → Sync → Sync Now** syncs the open book at once, and the status bar shows how it stands. With **Sync automatically** off, books sync only then: the status bar still shows **Changes to fetch** when you come back to the book, and an agent is told so before it saves. On a book with conflicting edits on two Macs, Sync Now merges every non-conflicting change and opens a conflict dialog where you can pick This Mac or Other Mac per conflict (or apply one side everywhere), with an option to also save a backup copy. Structural incompatibilities (such as switching templates or books without a common sync history) fall back to saving a whole-book conflict copy.

## What syncs

What a photo syncs follows from where it comes from:

| Photo | Syncs | Original |
| --- | --- | --- |
| Copied into the book | Its details and a 1400-pixel preview | Uploads after the book syncs, and downloads on your other Macs |
| Linked file | Its details, a preview and its file name | Stays on its Mac; locate it on each Mac |
| Lightroom Classic | Its details and a preview | Stays in the catalog on its Mac |
| Apple Photos | Its details, a preview and its iCloud identifier | Prints on any Mac signed in to the same iCloud Photos library |

The book's text, files, template, layout and settings always sync. On a Mac without a photo's original, the book shows its preview, and **Book check** says in one line that the originals are needed for printing. Exporting without them asks first and marks the pages.

### The template library

Your imported template library syncs too, as account-level data rather than as a book you turn on separately. Imports, replacements and removals reach your other Macs; built-in templates ship with the app and do not sync. This uses **Sync automatically** like book sync, and **Sync Now** also reconciles the library. Existing books keep their own template copies and do not change when a library entry does.

A template that arrives from another Mac is validated and gets its preview rendered there. Its network permissions do not travel: allow its declared sites separately on each Mac. If two Macs change the same template before either has synced the other's change, a deterministic winner replaces the active library entry on both; there is no template conflict dialog yet. A template that cannot be synced on this Mac, for example because it needs a newer version of ImageFlow, is skipped and named in the **Synced Books** window; the rest of the library still syncs. If you signed in to another Apple Account, template sync pauses; **Sync Templates Here** in the window merges this Mac's imported templates with that account's. Template archives and their sync history count toward iCloud storage and are not pruned by **Clean Up**, which currently manages books only.

Originals upload in the background after the book has synced, so the other Mac can open the book before they arrive; it shows those photos as **Original still uploading from another Mac**. With **Keep originals on this Mac** (Settings → Sync, on by default), originals download in the background after each sync; without it, only previews are kept until **File → Sync → Download Originals**. An original that a Mac added a week ago and never uploaded (the Mac was not opened again) is shown as **never uploaded from** that Mac: open the book there to upload it.

## The library

The Welcome window (**Window → Welcome to ImageFlow**) lists the books on this Mac and, once sync is set up, the books in your sync that are not on this Mac yet.

| A book… | Shows | You can |
| --- | --- | --- |
| On this Mac, syncing | **Synced** | Open |
| On this Mac, not syncing | **Not syncing** | Open |
| Only in your sync | Its cover, title and last change | Download… |
| Deleted from sync on another Mac | **Removed from sync** | Keep Here Only, Sync Again |
| Synced by a newer ImageFlow, on a Mac that can run it | **Needs an update** | Update ImageFlow…, or Restart to Update |
| Synced by ImageFlow 1.2 or later, on a Mac that cannot run it | **Needs ImageFlow 1.2** | Nothing: see below |

Right-click a book or press Shift-F10 for its actions. **Manage Synced Books…** opens the Synced Books window, which lists the same books to turn them on and off. Right-click a book there for **Delete from Sync…** and the rest.

- **Download…** asks where to save the book, with its title as the name, and opens it. It never replaces a book: if the name is taken there, choose another. A book Macs changed at once asks first which version to download. The book's row shows how much has arrived, with a button to cancel; a cancelled download leaves nothing on your Mac. The book arrives trusted; the first time its template loads maps or data, ImageFlow names the sites once.
- **Stop Syncing on This Mac…** leaves the book and its copy in your sync as they are; your other Macs keep syncing it.
- **Delete from Sync…** removes the book from your sync for every Mac, after asking. The copies on your Macs stay where they are, but only with what each Mac has: an original that no Mac downloaded (with **Keep originals** off, or still to download) is lost with the book, and a book that is on no Mac is gone for good. The question says how many originals of this Mac's copy are not on this Mac. Your other Macs show the book as **Removed from sync** and push nothing for it; there, **Keep Here Only** keeps it on that Mac without syncing, and **Sync Again** syncs it as a new book. A book synced by a newer ImageFlow can be deleted only from that version.
- **Update ImageFlow…** checks for a newer ImageFlow in **Settings → General**. Once an update is downloaded the button reads **Restart to Update**, and restarts into it.

### Books you have converted

A book of ImageFlow 1.1 that you only look at in 1.2 syncs as before, with Macs on either version. Once you have let 1.2 convert it on one Mac, your other Macs with 1.2 follow at their next sync:

- A Mac without changes of its own takes the converted book and says so once, at the bottom of the window. It asks nothing and makes no copy. Linked files stay linked to where they are on that Mac.
- A Mac with changes that have not synced asks first, and the status bar shows **Converted on another Mac**. **Convert** saves the book on this Mac in the new format too and then joins the changes of both. **Keep a Copy and Convert** also leaves a copy beside it that ImageFlow 1.1 opens. **Not Now** leaves the book on this Mac as it is, and it does not sync until you click **Converted on another Mac** or choose **Sync Now** and convert it. Your other books go on syncing.

### A book that ImageFlow 1.2 has saved

ImageFlow 1.2 needs macOS 15 or later on a Mac with Apple silicon. ImageFlow 1.1 is the last version for macOS 13 and 14, also on Apple silicon. 1.2 asks before it saves a book of 1.1 in its new format ([Books from ImageFlow 1.1 and earlier](books-and-sources.md#books-from-imageflow-11-and-earlier)). From then on 1.1 no longer opens that version of it and no longer syncs the book:

- On a Mac that can run 1.2, the book shows **Needs an update**, and the status bar of the open book **Update to sync**. Update ImageFlow and the book syncs again.
- On any other Mac it shows **Needs ImageFlow 1.2**, with the reason when you point at it. There is no update to take there. The copy of the book on that Mac stays as it is and still opens; it no longer receives changes, and changes made to it there are not sent. A book that is only in your sync cannot be downloaded to that Mac.

Nothing is written in either case: not to the book, and not to your sync. Your other books go on syncing. Such a book cannot be deleted from sync from a Mac on 1.1; do that on a Mac with 1.2.

A book that syncs on this Mac stays in the list, however many books you open. **Remove from Recents** takes any book off it: one that is in your sync is deleted from sync too, after the same question **Delete from Sync…** asks, because it would otherwise come back as a book not on this Mac. One that has not synced yet, or was deleted from sync on another Mac, just stops syncing here. A book synced by a newer ImageFlow can be removed only after updating. To remove a book from your Mac, move it to the Trash in Finder.

## Storage and Clean Up

The Synced Books window shows what each book takes up in your sync, and the total below. The figures fill in while it is open. Point at a book's size to see what it is: previews, originals, covers, and its texts, files and history. The tooltip also says how much of it the book no longer uses, and from when Clean Up can free it.

Your sync keeps every version of every book, but not every photo. When you remove a photo, or a book gets a new cover, the old original, preview and cover stay in your sync until you choose **Clean Up…** in the Synced Books window:

- Clean Up first says how much it would free, and asks once more before it deletes anything, since what it deletes is gone for every Mac.
- It deletes originals, previews and covers that a book has not used for a week: the week starts when you remove the photo or change the cover, so your other Macs have that week to sync before the original goes. Anything uploaded in the last week stays too, so a Mac that is in the middle of syncing loses nothing. A book changed on two Macs keeps what either version uses, and a duplicate still copying an original keeps it in the book it was duplicated from.
- A book's text, files, template and history stay. Clean Up leaves a book alone when it cannot read what the book uses (for example, one synced by a newer ImageFlow).
- If you add a photo back while Clean Up runs, its original stays. In the rare case that an original or preview goes anyway, a Mac that has it uploads it again at its next sync.

### Duplicating a synced book

**File → Duplicate…** makes a new book, which syncs as a book of its own. iCloud cannot copy inside your storage: the duplicate's originals are uploaded again (from this Mac, or downloaded from the book you duplicated first, when this Mac keeps only previews) and count toward your iCloud storage a second time. The question before you duplicate says so.

## When sync is slow

ImageFlow writes how long each sync takes, and where the time goes, to a log on your Mac: **Help → Show Sync Log** shows it in Finder (`~/Library/Logs/ImageFlow/sync.log`). Each sync, status check and upload of originals is one line: the book (the start of its sync ID), how it ended, how long it took, how many operations it asked of the remote (one may take several requests), and how long it waited because the remote asked it to slow down. Betas also list each operation. The log holds no content of your books and is never sent anywhere. When you report a slow or failing sync, attach it.

## Your sync is yours

ImageFlow treats your iCloud sync as your own: books you download from it are trusted, and template changes that arrive through it may load the sites their template declares without asking. Keep it that way:

- Books you get from someone else open untrusted and do not sync until you trust them.
