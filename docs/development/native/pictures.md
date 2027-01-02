# Pictures and linked files

Where the pictures, texts and files of a book come from, and how they are drawn and printed. Part of [How the native app works](index.md). Paths such as `Sources/Book` and `web` are below `mac/`.

## Pictures in Swift

`Sources/Pictures/` (target `ImageFlowPictures`) follows the pictures of a book and makes the editor's renditions, of which the app uses the thumbnails. It knows neither AppKit nor the canvas,
so it builds for iOS too. Tests:
`swift test --package-path mac --filter PicturesTests`.

**In the app** `PictureLibraries` is made at launch and shared by all books. It writes `lightroom-bridge.json`, which the
plugin looks for, and removes it at the end. Each open book has a `DocumentPictures` (`Sources/OpenBook/`): it follows the photos of the book, writes what
is learned through `BookSession.record(pictureFacts:)`, and holds changes back while the user edits in the page. `LocalDrawings` has the
sheets drawn again that show a picture which arrived, and while previews come after 1.5 s, 5 s and then every 10 s. The previews of open books are never evicted; the limit of 1 GB is for the others, and is kept
once a book is open. Opening Lightroom Classic and installing its plugin is `LightroomApp`; the app offers it where Import Selected from Lightroom Classic… finds no plugin.

**Two apps at once**, two runs of this one or this one and Electron. The one started last writes the bridge file. The plugin stays
with the app it is connected to until that ends, and then reads the file again. An app removes only a file of its own. If the one that wrote it last
ends first, the other keeps its connection, but Lightroom, once restarted, does not find it.
Electron evicts previews at its start without knowing which books are open here.

| Part | What it is |
| --- | --- |
| `PictureProvider`: `PhotosProvider` (over `PhotosSource`, which a library is handed over as), `LightroomProvider` (over `LightroomListener`) | A library that pictures come from: whether it can be read, what it has of a picture, and what changed |
| `PicturePreviewStore`, `PicturePreview` | The previews of all books, and how one is made small |
| `PictureFetch`, `BookPictures` | What an open book fetches, and how each of its pictures is shown |
| `BookFileSources`, `FileSource`, `PhotoFile` | Pictures and texts that are files: their digests and previews, and when they change |
| `BookMirror` (`Sources/Book`) | The copies of linked texts and parameter files in the book |
| `PictureRenditions`, `BookThumbnails` | Thumbnails, pictures for print, and their cache |
| `PictureDetails` | What the asset panel says of a photo |

**What stays as it is**, because users' books and Lightroom's plugin have it: the locators in `photos.json`; the entries of
`assets-meta.json`, fields of a newer version included; the revisions, letter for letter (one that came out differently
would fetch every preview of every book again); the plugin protocol; the preview store
(`<userData>/Cache/proxies/<digest>-preview-v1.(jpg|png)`, 1 GB, least recently used first), which is data and no cache
([0021](../../decisions/0021-what-is-kept-where.md#the-previews-are-not-a-cache)). The keys of renditions (512 MB) are this app's own to change (`PictureRenditions.version`). The renditions and the originals for print can be made again, so they are in
`~/Library/Caches/<bundle id>/pictures`, which the system may clear and no backup holds; the release build moves the Electron app's `<userData>/Cache/renditions` and
`Cache/originals` there once (`PictureLibraries.ofApp`). An app that was given `--user-data`, and every check, keeps them in that folder. `Tests/PicturesTests/Fixtures`
holds what the Electron app's own code wrote, and stays as it is.

**`BookPictures`** is the part a book's session uses. `open(pictures)` returns how each is shown now and fetches missing
previews in the background, one fetch per library (4 pictures at once from Photos, jobs of 24 from Lightroom, 8
compressions). `events` is one stream of status, changes and progress; what a busy consumer has not taken is merged.
Reports of a library are looked at once it was quiet for 0.3 s, or after 2 s. While `setEditing(true)`, changes wait.
The facts are kept by whoever implements `PictureFactStore`. A picture in `redrawn` has another preview, perhaps under the
digest it had: ask `PictureRenditions` for it again.

Nothing waits for ever: a picture from Photos is given up after 60 s without progress and asked for with the next look; a
place's time zone has 15 s, in the background, and arrives as a change (`PlaceZones.shared` asks Apple's geocoder once for a place, for Lightroom's
pictures and those of Apple Photos alike, and gives the question up when nobody waits for it any more); a connection without a request is closed after
10 s; and a listener that fails starts again with a new port and token.

### Import from Lightroom and Photos

*Import Selected from Lightroom Classic…* and *Import from Photos…* are the app's own (`BookWindowController+LibraryImport.swift`). `PictureLibraries` says which photos are meant
(`selectedInLightroom()` asks the plugin, `named(picked:)` gives the picker's choice its cloud identifiers), and `BookEditing.add` puts them on the list with the command `add_sources`, one step of Undo called "Import assets".
A photo that the book has is not added again. Everything else follows from the changed book: `DocumentPictures` fetches the previews and facts, and the strip shows them. No sheet is drawn again, since none shows the new photo.
What the plugin's own *Send to ImageFlow* sends goes into the book in front. *Refresh from Lightroom Classic* fetches pictures anew; one that was edited there since has the badge “Out of date”.

### Files, and originals that were moved

Files come into a book (`BookEditing+Sources.swift`), from *Import…*, a drop, or a drag out of Photos.

- **Looking comes first** (`FileImport`): photos, Markdown texts and the types the template's file parameters accept; folders with all that is in them, in Finder's
  order. A photo with the bytes of one that the book has is the same; a text or parameter file only as the book's own copy of a file of that name. Every file is read whole before the book changes.
- **Copied or linked** is the book's setting; Option in a drop, or the panel's choice, is the other for these files. A linked one is approved on this Mac before the book refers to it (`BookSession.approve`).
- **Copies** (`BookSession.copyIn`, `BookImport`) are made in a folder of their own in the book and then renamed. A record in the state folder names them until the book on disk lists them, so the next opening after a crash takes away
  what no list names. If the edit is refused they are taken out at once.
- **One command**, `add_sources`, puts all on the lists: one step of Undo. **Undo leaves the copies in the folder**, as the Electron app does, since Redo needs them.
- **Photos dragged out of Photos** arrive as files inside its library, small copies that Photos keeps for itself. The system's drag pasteboard names the photos, and those are linked (`PhotosDrop`). A file from there that the last drag does not name is refused.
- **Locate…** takes the chosen file for the source, whatever its bytes are. **Locate Folder…** looks for everything that is missing: a file at its own path only needs to be approved; any other is found by name and bytes, which are known of photos from their
  facts and of linked texts and parameter files from `mirror/`. Of several matches none is taken, and the message names them. The command is `relocate_sources`, which also takes a relative path, for a new name in the book's folder. **It is no step of Undo**, and Undo of another edit leaves the original where it was found.

**Without being asked** (`SourceSearch.inChosenFolders`, once for a source or folder): originals that are missing are looked for in the folders that were chosen with Locate Folder… before, which `locations.json` has. Only the bytes count there, never the name that the book gives, so no book has this Mac
read a file by naming it. An original on a disk that is not connected (`/Volumes/…`) is away, not missing, and not looked for: a backup of it is not to take its place. A folder with too much in it is forgotten. A linked text or parameter file that got another name in its folder is found by its
file number and the time it was created or, where that is not known, its size and date (`BookFileSources.follow`). Neither is a step of Undo; the status bar says it.

### Where linked files are

A linked source's entry in the book is `{ "linked": { "name": … } }` (ADR 0019). Where the file is on this Mac is in `locations.json` in the book's state folder: by the key of the source (`photo:<id>`) a bookmark, the last
path and, for a parameter file, the types that were allowed; the last eight folders of *Locate Folder…*; and the identifiers that Apple Photos has for its photos on this Mac.

- **Having an entry is the permission.** Only what the user does makes one: an import, *Locate…*, *Locate Folder…*. A source that is found by its bytes in an allowed folder gets one, too.
- **`FileBookmark`** resolves by path first and then by the bookmark, so a file that was renamed or moved on its disk is found, and one that another program replaced where it was is still that file.
- **A book of formats 1 to 7** still has the paths itself. There an entry of `locations.json` comes first, and else the path of the book counts if `approvals.json` allows just that one.
- **`unapproved`** has the paths of a converted book that nobody had approved. They allow nothing, and serve only Locate Folder….
- **`prepared`** marks what was taken over for a conversion until that has happened. Such an entry gives way when the book has another path by then (`SourceLocations.take`, `settle`).
- **`approvals.json`** allows a source of a converted book that has no entry yet, by its key and the name of the file (`SourceLocations.takeGrants`).
- **A damaged file** is read entry by entry, and kept as `locations-damaged-<digest>.json` before a new one is written.
- **Relocating** writes `locations.json`, and changes the book only if the file has another name. A book of formats 1 to 7 is not converted for it.
- A damaged file means that the user is asked again. One of a newer version is never overwritten.
- Duplicate, a Finder copy, a move and a restore treat it as `approvals.json` (`BookClaim`).

### Copy into Book

*Copy into Book…* and *Copy All into Book…* (`BookEditing+Copies.swift`, `BookCopies`) copy the originals of linked files into the book's folder; photos of Lightroom Classic and Photos are made by their app in full size.

- **It always asks first**. The question, and the answer afterwards, name the texts and files whose original is away: of those the book's own copy (`mirror/`) is taken, which may be older.
- **A text that is written meanwhile** is copied as it is at the end. The photos are copied first, which can take minutes; then the texts are saved in their editors, which take no keys until the book has the copies, and just before the edit each text and file is compared with its copy
  (`BookSession.areCurrent`) and copied anew if it differs.
- **What cannot be read is said first** (`OpenBookPictures.unreachable`, by the rules of the copying itself): instead of the question a sheet (`UnreachableCopiesView`) says how many originals are away and where they are, by library and folder, with a few of the names; *Copy List* puts all of them
  on the pasteboard. *Locate Folder…* looks for them, and *Copy the Other …* goes on to the question with the rest.
- Nothing is made if an original goes away after that. A photo that its library cannot make stays where it is, and the answer names it.
- The copies come into the folder as those of an import do: with the record that a crash is cleaned up by, and then one `relocate_sources`. That is refused, and the copies are taken out, if a source was located or replaced meanwhile.
- **It is no step of Undo**, as in Electron, and the question before it says so. The originals are only read.

### Files the book no longer uses

Undo of an import and removing an asset leave the copy in the folder, for Redo. `BookSession.unusedFiles` lists those in `photos/`, `texts/` and `files/` that nothing names: not the book, no step of Undo or Redo, not the version of Revert to Last Opened or the place where that would look for a source that was located or copied since, not `project.json` and `photos.json` as they are on disk, no import that is under way. None is listed while a change of another program waits for the user. Any string of a
manifest counts as a name, so a field of a later version keeps its file. Manage Assets says how many there are; *Review…* lets the user choose, with nothing chosen at first, as in a folder that other Macs change a file can come before the book that uses it; what is chosen goes to the Trash, if it is still as listed and still unused. Nothing goes there by itself, and nothing is deleted.

### Pictures that are files

`BookFileSources` follows the photos in the book's `photos/` and the linked photos, texts and parameter files outside it, one actor for each open book.

- **Where a file is** comes from the book (`photos.json`, `project.json`) or, for a linked one, from [`SourceLocations`](#where-linked-files-are). A linked file that is not allowed there is not opened, looked at or watched: it
  is `unapproved`, and shown from the preview the store still has.
- **What is made of it** is what Electron makes: the SHA-256 of its bytes as digest, the preview under that digest in the shared store, and its fact (size, date, camera, rating …), without `revisions`.
- **Nothing is read twice.** `pictures.json` in the book's [state folder](book-store.md#state-of-this-mac) holds the stamp each file had and its digest. A file with the same stamp, whose fact and preview are there, is not opened.
  A lost `pictures.json` costs reading the files again, no more.
- **Watching** is by folder, with FSEvents (`FolderChanges`). A folder on a volume that does not report changes is looked at every 10 s. A file is read once it was quiet, and not while the user edits in the page.
- **`mirror/`** holds copies of the linked texts and parameter files, for other Macs. `BookSession.record(mirror:linked:)` writes it as Electron does, outside the journal and Undo like the facts. `take(mirror:)` puts copies there that other Macs sent (see [the sync engine](sync.md#what-is-written-in-which-order)).
- **A linked text or parameter file that is there and was not taken** (`PictureProblem.isUnverified`: it cannot be read, is larger than a text (5 MB) or another file (20 MB) may be, or macOS denies it) is not known, and an export or a check that the user asks for ends with what is wrong with it. One that is away, as its disk is, or missing leaves the copy in `mirror/` in use.
- A linked text or parameter file that changed is an event of its own (`linked`). Only the sheets that show it, or a changed photo, are drawn again.

### The asset strip

`StripAssets` (`Sources/Panels/`) puts together

- what the book says (`BookSources`, `Sources/BookCore/Live/`): its photos, texts and parameter files, where each is used or set aside, and the types of file its template takes;
- how each picture is (`OpenBookPictures.details()`): state, thumbnail, size, date, rating and the rest of its fact;
- what the texts hold (`TextExcerpt`): from the book as it is edited, and of a linked one from its file, or from `mirror/` while that is away.

`AssetState+Book` makes the strip's state of it, which is there as `StripAssets.latest`: the strip, Manage Assets and the Inspector follow it ([when it is read again](documents-and-window.md#what-is-read-again)). A photo that is not as it should be says so on its tile (`AssetItem.stateLabel`): Loading, Missing, Offline, No access, On another Mac, Not approved, Unavailable; the tooltip has the
whole reason. Its thumbnail stays if there is one. Missing thumbnails are made in the background and come in groups. Retry in a tile's menu looks at the files and asks the libraries again; a photo of Lightroom that is offline also offers to open
Lightroom Classic, and a file Locate… and Locate Folder….

### Drags

The canvas (`CanvasDrops.swift`) takes three kinds of drags, over the live editor too, as that view registers for none. `BookWindowController+Drops.swift` says where one lands and makes one edit of it, on the live sheet and on a preview alike.
No page is asked: the page that draws a sheet says where its boxes are (`SheetPlaces`, event `places`; `measureSheetMetadata` of `src/render.tsx`), and that is kept as an attribute of the preview's file, so it goes with every link and copy of it.

- **Tiles of the strip.** A selected tile takes the whole selection along, any other goes alone and leaves the selection as it was. The first one goes into the box under the pointer, whatever that holds, the others into empty boxes of their kind in
  the layout's order, and photos that are left over to the first photo set with room (`LiveBook.plan`, after `sourcePlan` of `src/source-placement.ts`). Beside the boxes they fill the empty ones.
- **Files** of the Finder, and those that another app has yet to write (`NSFilePromiseReceiver`). On a box they are imported and the first that fits is placed; a photo set gets all photos. Beside the boxes, on the strip and anywhere else in the
  window (`FileDropView`) they are only imported. A drag with nothing the book takes is refused, and Option turns copying into linking and back.
- **The photo or text of a box.** On its sheet the page moves it. Where the drag leaves the sheet, or comes within 48 points of the canvas' upper or lower edge, the app begins a drag of the system with it (event `carrying`), which goes to
  any sheet; the canvas scrolls at these edges. It moves into an empty box, swaps with a filled one, and joins a photo set at its end (`drag_content`).

What would get the drop is outlined: the box, or the sheet if its empty boxes would be filled. Where nothing is outlined, tiles and the content of a box are refused. A preview that was drawn before the app kept the places has none: its sheet
takes tiles as if they were dropped beside its boxes.

**The Files tab** has a menu “…” with Locate Folder…, Copy All into Book… and Manage Assets…; the filter has *Needs Attention Only*. A double click is Quick Look, ⇧ with the arrows extends the selection, Home and End go to the ends. The View menu of the strip has a switch for each mark that the photos' libraries know (stars, flags, colour
labels, favorites); a rejected photo is dimmed while its flag shows.

**Manage Assets** (Assets menu, `ManageAssetsWindow` around `ManageAssetsView`) lists all assets of a book in a table, with filters by kind and by what needs attention. Its commands are those of the strip, for all that is selected, and its questions appear in it. It never becomes the main
window: menu bar and Undo stay those of the book.

**The tiles** are SwiftUI, in a row whose places are known before anything is drawn (`AssetTileLayout`): a photo's width follows from its shape and the height of the strip. So only the tiles in sight and a few on either side are made, a resize scrolls to the right place in
the same step, and clicks and scrolls need no collection view. `AssetStripView` around them keeps what only AppKit has: the files dropped on the strip, the wheel over its header, the keys, the context menu, Quick Look and the drag of tiles (`AssetTilesHost`: SwiftUI drags several only from macOS 26 on). A drag of a selected tile takes the whole selection along,
one of any other tile that tile alone. There is no selecting with a box: ⇧ and ⌘ extend the selection, and a click on a heading takes its group.

The top edge of the strip is dragged to make it taller, from 120 points to half the height between the toolbar and the status bar (at most 600). The tiles have no size of their own: photos fill the height in one row, text cards show more lines, and files a larger icon. While it is dragged, goes to the compact row or back, or gets another width, what is in the middle
of the tiles stays there (`AssetStripCentre`): held by the asset, not by a distance, until the user scrolls. A list that is all in view stays at its beginning. The height
is the window's ([Whose a choice is](documents-and-window.md#whose-a-choice-is)). In a narrow window the header first shortens the search, then shows its buttons as symbols with tooltips, then leaves out the filter chips and the counts (`AssetHeaderState`).

The strip follows edits, changed files and libraries, at most every 0.3 s, or 1 s while previews come. While the template cannot be read, everything that is kept counts as used, and the spreads are numbered.

### What a digest means (#587)

**The digest of a picture without a file is the name of its preview, not a checksum.** It is made once, from the bytes of
the first preview stored of new content. After that it is looked up and compared with other digests, never computed again
from a stored file. Whether a picture changed is told by its library's content revision, which no encoder influences.

1. The preview is stored and the content revision is the recorded one: digest and preview stay, whoever made them.
2. The content revision is the recorded one but the preview is gone (pruned, or not synced): the new one is stored under
   the recorded digest.
3. The content revision moved, or the user chose Refresh: a new preview, named by its own bytes.

So the first time an updated Mac opens a book whose previews Electron made, nothing is fetched, recorded or uploaded for
them; only edits from then on make previews with ImageIO. When two updated Macs sync that book, both hold the same
digests and there is nothing to send. An edit in a shared library reaches both, each makes its own preview, and their
digests may differ. Sync compares the content revisions (`PushedFacts.haveSameContent`): if both facts are of the same content of the same
picture, the version that is on the remote keeps its fact and its preview, this Mac takes them, and nothing goes up. Without a content revision on both sides the digests are compared. Sync checks downloaded bytes against their own SHA-256 beside the digest, which stays right.

Two costs. A preview remade under rule 2 does not have the bytes a snapshot recorded: should the remote lose that
preview, this Mac cannot put it back as it was, and its next push uploads its own. And an edit that moves the content
revision but no pixel counts as a change once, where Electron, comparing its own bytes, saw none.

**A "relink" that points a photo ID at another asset must remove its fact.** With the same revision (which holds only the
last edit, the size and the caption, for Photos), another photo would keep the old one's preview, and one remade under
rule 2 would put the new photo's pixels under the old digest.

**The 1 GB limit of the store can evict previews of a large book.** The one real store looked at holds 1.0 GB already.
What is evicted is fetched again, under rule 2, where its library can be reached.

ImageIO's quality 0.5 is about mozjpeg's 82: on 51 photos of a real book at 700 px, 33.2 dB to 32.6 at 9% more bytes.

CMYK originals convert to slightly different colours than Electron's, as ColorSync does it here ([how much](#print-and-export)).

### Thumbnails of the asset strip (#614)

`PictureRenditions.thumbnails` hands out what is on disk at once and makes the rest 8 at a time (fewer on a small Mac).
On a real preview store of 3,801 previews (1 GB, in the system's file cache; Apple M6, release build):

| At a time | None made yet | All made |
| --- | --- | --- |
| 1 | 27.3 s (7.2 ms each) | 0.18 s |
| 4 | 6.8 s (1.8 ms each) | 0.17 s |
| 8 | 4.2 s (1.1 ms each) | 0.18 s |

For the 1,193 pictures of #614 that is about 1.3 s once and 0.06 s from then on. They take 20 KB each. To measure again:
`IMAGEFLOW_REAL_PROXIES=<copy of a store> swift test --package-path mac -c release -Xswiftc -enable-testing --filter PicturesMeasurements`.

### Books in the Finder

Two extensions, which macOS starts without the app, each in a sandbox in which it may read the book it is asked for. Neither has a module of the app or starts Chromium.

- **The thumbnail** (`Sources/ThumbnailExtension`) is a cover, drawn from the first photo of the book or from its title.
- **Quick Look** (`Sources/PreviewExtension`) shows the pages as a PDF, made of the previews that the app keeps between launches (`PreviewCache`), which it may read and nothing more. It finds them by what the cache names them by: the title,
  the template, the canonical folder path, the book ID in the project when present, and the ID of each sheet. `PreviewExtensionAppTests` holds both to the same names.
  - A sheet is as it was drawn last. Of a book that changed since, by sync or by an agent, Quick Look may show an older page than the app would.
  - A sheet without a preview says so on its page. A book without any shows its cover, its title and how much is in it, and that its pages are here once it was open: on another Mac, after the system cleared the caches, and after the book got
    another title, path, book ID or version of its template.
  - Finder copies can share a book ID and all sheet IDs. The cache key includes the full path to keep their pages separate. Older caches lack that distinction, so the app rebuilds previews on first open after the upgrade.
  - It stops after 120 sheets and says how many more there are. Those take about 2 seconds of an M6 Mac and up to 0.4 GB, with previews of 6 MB each.

### Print and export

`PictureRenditions.print` makes the renditions for print (`-print`) as sharp does for the Electron app: upright, in sRGB, mirrored and
then turned as the box says, scaled down to the placement's width and never up, as JPEG, or as PNG with transparency. An upright
sRGB JPEG that needs none of this is passed through. Three are made at once: a photo of 24 megapixels takes up to 0.45 GB meanwhile.

The scaling is vImage's Lanczos. Against sharp's lanczos3, for three sample photos from 6000 to 1600 pixels across:

| | Island | Aurora | Peaks |
| --- | --- | --- | --- |
| vImage, as used | 41.7 dB | 43.5 dB | 43.6 dB |
| vImage, high quality (5 lobes) | 40.1 dB | 42.5 dB | 41.1 dB |
| Core Graphics, high | 36.5 dB | 39.3 dB | 34.9 dB |

What the JPEG then loses, and its size:

| | Island | Aurora | Peaks |
| --- | --- | --- | --- |
| sharp, 95, 4:4:4 | 41.4 dB, 875 KB | 41.6 dB, 784 KB | 42.6 dB, 695 KB |
| `FullColorJPEG`, 95, 4:4:4 (used) | 41.4 dB, 879 KB | 41.7 dB, 786 KB | 42.7 dB, 706 KB |
| ImageIO, 0.98, 4:2:0 | 39.8 dB, 817 KB | 40.7 dB, 740 KB | 41.1 dB, 660 KB |

ImageIO halves the colour resolution at every quality, 1.0 too, and none of its options changes that; single pixels are then wrong by up to 83 of 255, instead of 27. So `FullColorJPEG` writes the file: a baseline JPEG
with libjpeg's tables for the quality, which are the ones in Electron's files, the fixed codes of the standard, and an sRGB profile. It works on all cores, about 70 ms for 24 megapixels.

**CMYK originals** come out slightly different from Electron's, since ColorSync converts them here and lcms there. The same photo in the Generic CMYK profile differs by 0.9 of 255 in the mean and 12 at most, in sharp's own CMYK
profile by 2.3 and 35. The rendering intent makes no difference, and neither of the two is the right one, so this stays.

`OpenBookPictures.printOriginals` finds the originals: files from their places, pictures in a library made by the library. A photo that cannot be had is printed from its preview and
its page marked.

**What a library made is kept** in `pictures/originals` of the caches (`PictureOriginalStore`; above), so the next export has it at once, and the renditions made of it for print too. The name has the
picture and a revision (`PictureRevisions.printKey`):

- In Lightroom any change that it counts makes the photo anew, a rating too: the hash of the develop settings may miss an edit (ADR 0011). In Photos the content revision, which moves with every visual edit;
  a new caption does not count. (Electron asks again for that too.) One that changes while it is made is asked for up to three times.
- A file reaches the disk before it gets its name, as do the renditions for print, and is looked at once in each run of the app before it is printed: one that is not whole is made again.
- A whole file is never replaced, as another export may be reading it: a photo that is in a book twice, or in two books, is printed from the same one.
- The store holds 5 GB. The older versions of a photo, then those used longest ago, go when the app starts, and nothing goes that this run of the app has printed.

**Export Proof…** (⌥⌘E) prints 1, 4 or 12 spreads to an A4 sheet, for reading. The shared page lays the sheets out (`view=proof`, `view=cover-proof`; `src/proof-sheet.ts`), with photos no
larger than they show there. `SwiftPages.proof` draws the spreads, then the cover, in one hidden page after the other, and `PrintedBook.bind` puts the cover first. A cover that cannot be drawn is left out, which the
notice says. The choices are SwiftUI (`ProofOptionsView`) in the accessory view of an `NSSavePanel`, since SwiftUI's `fileExporter` has no place for choices; `ProofChoices` remembers them.

**Print…** (⌘P) is that proof on paper (`BookJobs.printProof`). It asks the same choices in a sheet (`ProofPrintView`), makes the proof as an export does, so all that is typed is in it and a cancel ends it, and hands its PDF to the
system's print panel with the pages fitted to what the printer can print on (`PrintRun`, an `NSPrintOperation` of PDFKit). The panel has the printer, the copies, the paper and the system's own preview. The PDF is in the window's own folder
only until it is read. The window says how it ended: printed, cancelled, or why not. The print format of the book is not printed this way: it has bleed and sizes that are for a print service, whose file is the exported PDF.
What the app asks of the system is a port (`AppPorts.print`), which notes the job in a check and prints nothing; the test of the operation writes it into a file.

**The question before an export with problems** (`ExportQuestionView`, a sheet) and the notice after it have their words from `ExportReport` (`Sources/BookCheck`). Originals that cannot be had are
one line for each cause. After the export of the content its findings, those about the PDF itself included, are the Book check of that state of the book, with the rows for its panel (`ExportReport.exportCheck`, `CheckPanel`; a text is named after its file there); what the last check said of the cover and of the template's types
stays (`BookChecks.printed`). If the book was not checked in that state, a check follows. In UI checks nobody is asked, unless `export` is told `"asks": true`.

## Photos and Lightroom pictures

Pictures that are not files (Apple Photos, Lightroom Classic) are read through their providers and travel to the pages
as files. The app reads the libraries itself, one set for all its windows: see
[Pictures in Swift](#pictures-in-swift).

- **PhotoKit** (`Sources/Photos/`: a small `PhotosLibrary` protocol, `PhotoKitLibrary` for the real one) makes the calls of PhotoKit:
  the request options, the download from iCloud, the error codes and the facts.
- **Access.** A change of the status has the previews fetched again. A book with Photos pictures asks for access once per run when the status
  is not determined; "Allow Access to Photos…" in the strip's menu asks again, or opens System Settings when the user
  declined. Denied shows the same problem text as the Electron app.
- **Previews** are in `<userData>/Cache/proxies`, also for disposable copies. Those a book lacks are fetched in the
  background (status bar: "Loading previews n of m…"), and the sheets that show them are drawn again as they arrive. Retry clears failed requests.
  Pictures whose provider is not ready show a loading state in the strip (`AssetItem.isPending`). While the user is editing
  in the page (an open inline text, crop, element or parameter editor, or a spread being dragged: the page tells the app, event
  `editing`), changes of pictures wait.
- **Import from Photos…** asks for access through the same library (`WindowServices.photos`), so the answer to the
  system prompt counts for all windows, as for the open-time ask.
- **The prompt names ImageFlow only when ImageFlow is the responsible app.** macOS asks the app that started the
  process. `node mac/run.mjs` starts the app as a child of the terminal, so the terminal answers for it: Photos pictures
  then need a terminal that declares Photos use (Ghostty does; Terminal.app does not, and macOS then refuses the request
  or ends the app). `node mac/run.mjs --as-app` starts it through LaunchServices instead (`open -n -W`, with the
  environment passed by `--env` and stdin, stdout and stderr through named pipes), as the Finder would. ImageFlow then
  also answers for the folders it reads: started that way from a checkout on an external volume the book did not load,
  for a reason not yet found. The window checks in `mac/checks/` start the binary directly: they use the fake library.
- **Testing without a library.** The app uses a fake library only with `IMAGEFLOW_TEST_CONTROL=1` and
  `IMAGEFLOW_FAKE_PHOTOS=<fixture>`; the `photos` test-control command changes its status. `IMAGEFLOW_USER_DATA`
  (also only with test control) keeps the previews and the plugin's bridge file out of the real user folder. No automated check reads the real library; the PhotoKit path is tried by hand.

## Changes from outside

Another editor saving a text, a sync or an agent editing the template or `project.json` changes the open book, in place
and in a disposable copy alike: `BookSession` notices it (see [The book store](book-store.md#the-book-store)). Linked originals outside the
book are watched where they are (see [Pictures that are files](#pictures-that-are-files)). Photos of Apple Photos and Lightroom Classic are watched through their providers: they
load again when the provider becomes available or reports a change (see [Photos and Lightroom pictures](#photos-and-lightroom-pictures)).

- The live sheet follows every change. An open inline editor keeps its typing; if the field it
  edits changed, or its sheet is gone, it cannot be saved, and leaving it is refused until it is discarded.
- The sidebar, Inspector, asset strip and Undo follow, and only the sheets that are drawn differently have their previews made
  again (`LocalDrawings`). The live editor stays on its sheet, also when the sheet moved; when the sheet is gone,
  the one now in its place opens.
- A load that draws no sheet differently (`redraw` is empty), as when Lightroom connects and has nothing new, changes nothing
  on the screen: the page keeps its drawing and any editor open in it (`web/sheet/hostEdits.ts`).
- A book that does not load (a half-written `project.json`, say) shows why in the status bar and keeps the last good
  sheets; other sheets cannot open until it loads again.
- A template that fails to load, or is still loading, does not keep the window from closing or the app from quitting:
  only a save that fails does. Saved edits answer without the template, with the sheets' last names or their layouts'
  IDs.
- What becomes of an edit that was not saved yet, and of Undo, is said in [Changes from outside, and Undo](book-store.md#changes-from-outside-and-undo).
