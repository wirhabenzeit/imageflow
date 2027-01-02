# 0021: What the native app keeps where on a Mac

Status: accepted, 2 January 2027 (#806, the settings part of #902). It says where the app's own files are, which of two places is the truth where there were two, and what a later version may move. How a book is stored is [0004](0004-document-packages.md); what the Electron app left, and when its import goes, is in [0018](0018-native-app-swift-session.md#what-was-there-for-the-electron-app-and-when-it-goes).

## Context

1.2.0 kept all choices of the user in `preferences.json` in `~/Library/Application Support/ImageFlow`, except those about windows and panels, which were in the user's defaults. The books opened last were in `recents.json` and in the system's list of recent documents, and neither followed the other. The previews were in a folder called `Cache`, outside `~/Library/Caches`. Each was as the Electron app had it.

## Decision

### Settings

One module, `ImageFlowSettings` (`mac/Sources/Settings`), has all choices, at the bottom of the modules: it knows nothing of sync, of the views or of the import. The app makes one `NativeSettings` at its start (`AppServices.settings`) and hands it to whoever needs it.

| Choice | Where | Why |
| --- | --- | --- |
| Appearance, WebKit for books, automatic updates, update channel, automatic sync, keeping originals, notifications | the defaults of the app (`UserDefaults.standard`), under the names they had in the file | single values, where macOS keeps those of every app and an administrator can set them |
| Agent access | `preferences.json` | it lets other programs into the books. That it was turned off must be on the disk, or the user is told. The defaults report nothing of a disk that takes no writes: `synchronize()` was tried with a locked file and returned true |
| The storage that books sync through, and those before it | `preferences.json` | they change together, in one write, and name a folder |

- **The app's own folder decides.** In the user's folder the preferences are in the defaults, of the app's bundle ID, so a development build has its own. An app that was given a folder (`--user-data`, `--settings`), a check and a test have no defaults: `preferences.json` of that folder has all of it. So such a folder can be moved or thrown away whole, and leaves nothing in `~/Library/Preferences`.
- **A choice that was not kept is none.** After a change the value is read again. If it is not there, or is managed by an administrator, the change throws, and the window, the app and the next launch go on with what was there. What cannot be found out is that the daemon behind the defaults could not write to the disk; such a choice holds until the app quits, as in any Mac app.

**Migration.** At its first start the new version copies the values from `preferences.json` into the defaults, checks each, and then sets `preferencesVersion` there. Until that mark is set, the file counts. So:

- a start that is cut off anywhere, or whose copy fails, changes nothing of what the user sees, and the next start or the next choice does it again;
- a file that cannot be read is not copied and nothing is chosen over it; one that is damaged is put aside by the next choice, as before;
- the file keeps these values, as they were then. Version 1.2.0, and a build with another bundle ID, find what they know. What is chosen there afterwards does not come back into the newer version;
- the import from the Electron app still writes `preferences.json`, and goes by whether it is there. The first choice of a new user therefore makes that file, also if it is then empty.

The copied values are removed from the file by no version yet ([0018](0018-native-app-swift-session.md#what-was-there-for-the-electron-app-and-when-it-goes) has the row).

### The books opened last

`RecentBooks` is the list: `recents.json` and `Recent Covers` beside the settings. It has what the system's list cannot have: a cover, the book's ID, a bookmark by which a moved book is found, and books on a disk that is away. The system's list, which the Dock shows, is made from it (`SystemRecents`) and never read. An opening is noted there; a removal, a move, Clear Menu and each start of the app make it anew. A book whose disk is away is only in the app's list. Nothing is listed for a folder of its own, a copy or a check.

### The previews are not a cache

`Cache/proxies` in Application Support **stays where it is**, and is not moved to `~/Library/Caches`. What is in it looks like something that can be made again, and often is. But with sync off and the Photos library, the Lightroom catalogue or the disk away, the preview here is the only picture of a photo on this Mac, and the book is laid out and shown with it. macOS may clear `Caches` at any time, and nothing could bring such a preview back. Nor would a move be safe to begin with: 1.2.0 would not find them.

- Only the app removes previews: over 1 GB, those used longest ago, never those of an open book.
- They are in no backup. Each use changes their dates, so a backup would copy up to 1 GB again and again. After a restore they come from the library or the storage; until then a photo whose source is away has no picture.

`~/Library/Caches/<bundle ID>` has what can be made again at any time: `pictures/renditions`, `pictures/originals` (both moved there by 1.2.0), `previews` and `templates`. An app that was given a folder keeps the first two there.

**Versions of the caches.** The app alone decides them: `PictureRenditions.version` and `previewVersion` are part of the key of each file, and the compiler's fingerprint is part of the key of a compiled template. They still read `rendition-3` and `proxy-v1`, as in the Electron app, because nothing that is made has changed since, and another name would make every thumbnail again for nothing. The next change of size, colour or quality raises them.

### State of books

`books/<id>` stays in Application Support, unchanged: the lock, the journal of a save, the ledger of what was saved, the sync record and what a recovery needs. It is neither a setting nor a cache.

## Not decided here

The two logs, an export of diagnostics and reports of crashes (#806).
