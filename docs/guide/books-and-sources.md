# Books and assets

## Book documents

A book is a macOS document package such as **Senja.imageflow**. Double-click it in Finder to open it. Each book has its own window; reopening it brings that window forward.

Move, duplicate or back up the package as one item. **File → Show in Finder** reveals it. Select a book in Finder and press Space to page through it in Quick Look. It shows the pages as ImageFlow drew them last on this Mac; a book that was not open here yet shows its cover and title. Each book has its own template copy, so library updates do not change existing books.

| File or folder | Contents |
| --- | --- |
| `project.json` | Title, spread order, assignments, crops, settings and Markdown paths |
| `photos.json` | Photo IDs, the paths of copied photos and the names of linked ones, titles, captions, credits and alt text |
| `photos/` | Copied photos |
| `texts/` | Copied and newly created Markdown files |
| `template/` | Layout code, CSS, fonts and assets |
| `files/` | Copied template inputs, such as GPX tracks |
| `.imageflow/` | Only in books saved by older versions: their recovery data. Removed when the book is converted |

Changes save automatically. **Undo** and **Redo** cover edits made in ImageFlow during the current session. **File → Revert To → Last Opened** restores the book's saved state from when you opened it; the revert can be undone. **Revert To → Version on Disk** reads the book again as its files are now, for a change made outside ImageFlow that it did not pick up by itself.

## Books from ImageFlow 1.1 and earlier

ImageFlow 1.2 saves books in a new format. It opens a book of an earlier version as it is, and you can look at it, check, export and duplicate it without changing it. Before your first edit it asks once:

- **Convert** saves the book in the new format and then makes your edit. ImageFlow 1.1 and earlier can no longer open the book, on any Mac, and no longer sync it.
- **Keep a Copy and Convert** first puts a copy beside the book, such as **Senja (ImageFlow 1.1)**, which the older versions still open. The copy is a book of its own and does not sync. It usually takes no extra space; where it does, the question says how much.
- **Don't Edit** leaves the book as it is and closed to editing. The status bar then says **Not Editable. Convert Book…**; click it, or choose **File → Convert Book…**, to be asked again.

Undo does not take a conversion back.

## Copy or link files

**Assets → Copy Imported Files into Book** controls new imports for this book. Checked (the default), it copies photos, Markdown and parameter files into the package. Uncheck it to link to original files instead. Existing assets keep their storage. A chain symbol marks linked files.

To do otherwise for one import only, without changing the book's setting, uncheck or check **Copy into book** under the file list of **Import…**, or hold Option as you drop files: an Option-drop links where the book copies, and copies where it links. While you drag files over the book or its assets, a label at the bottom of the window says which it will do, and changes as you press or release Option; the pointer shows the alias arrow for a link and a plus for a copy.

The book itself holds only the name of a linked file. Where the file is, and that you allowed the book to read it, stays on this Mac, so a book you share or sync says nothing about your folders. A linked file that you move or rename on the same disk is still found.

Linked files refresh after external saves, so a photo you re-export from Lightroom to the same file shows its new version. If a photo's original goes missing, its last preview may remain visible with a warning. PDF export asks for confirmation when used photo originals are unavailable and marks affected pages. Copying linked photos into the book requires the originals.

### The book keeps a copy of linked texts and files

Linking a Markdown or parameter file leaves the original where it is, and the book follows your edits to it. The book also keeps a copy of each linked text and file as it last read it, in `mirror/` inside the package. So linking a text places its whole content in the book: whoever gets the package can read it.

- **When the original is away**, for example on a drive that is not connected or after the package was moved to another Mac, the book shows and prints the copy. Nothing is marked in the PDF and export asks nothing, because the copy is the whole text or file. Book check says how many texts and files are drawn from their copies and when the oldest was read; Assets marks them **Copy in book**.
- **The copy can't be edited.** Opening such a text offers **Copy into Book**, which makes the copy a text of the book and ends the link. To keep the link, reconnect the original's location or choose **Locate…**: for a text it stands beside **Edit Text…** in the Inspector, and for a text or file it is in the asset's context menu in **Assets → Manage Assets…**.
- **Copy into Book** and **File → Duplicate…** with **Include all files** work from the copy when the original is away.
- **When the original is back**, the book follows it again and brings its copy up to date.

Only texts and files the book uses are copied, never the rest of their folder.

**The copy syncs with the book.** For a synced book, linking a text therefore also places its content in your sync storage. Another Mac shows and prints the text from the copy without having the original. When you edit the original, the Mac that has it sends the new version by itself, and the other Macs show it after their next sync. If the same files are on the other Mac too, **Locate Folder…** in Book check finds them by name and content, and that Mac then follows its own files. That Mac remembers the folder for this book: a text or file linked later on another Mac, for example a new note from the same Obsidian vault, is found in it by itself after the next sync, when it has the same name and content there. Assets then lists it as linked, and a notice says so once.

## Manage assets

**Window → Assets** (⌃⌘2) and **Assets → Manage Assets…** open the same browser for the current book. It lists photos, texts and files, with availability badges and a **Filter** of its own, set apart from the photo strip's. Besides what the strip offers (see [Marks and filters](#marks-and-filters)), it filters by **Kind** (photos, Markdown, files) and to **Needs attention only**: assets that are unavailable or out of date in their source.

- Click, Shift-click or Command-click to select. Command-A selects the current filter.
- Choose **Actions** for the selection, right-click or press Shift-F10. Space opens Quick Look, Return reveals files, and Delete removes assets with Undo.
- **Copy N Selected into Book…** copies the selected linked files into the book. With nothing selected, the button reads **Copy All N into Book…**.
- Missing files are checked again when the window opens or regains focus. **Locate…** finds one missing file; **Locate Folder…** finds every missing file in the folder you choose, whatever is selected, and approves access to them. A file is found at the place ImageFlow remembers for it on this Mac, or by the same name and the same content anywhere in the folder; with two such files, choose **Locate…** for it. The book remembers the folder on this Mac: a linked file that is missing later, such as one that arrives through sync, is looked for in it by itself when the book opens and after a sync, by the same rule, and a notice says when one was found. Only files with the name of a missing file are read. Nothing is remembered in the book or synced, and **File → Duplicate…** without **Include all files** keeps the folders with the links. There is no command yet to forget a folder; ImageFlow remembers the last eight folders you chose for a book.
- **Import…** adds photos, Markdown and parameter files, and you can drop files from Finder onto the list. In the Assets strip's **Files** tab, which lists only parameter files, it adds only those. Files other than photos and Markdown import only when a file parameter of the template accepts their type, such as `.gpx`; other files are skipped. New files follow **Copy Imported Files into Book**. A file the book already holds is not added again: a linked file at the same path, a copied one by its path, or by its name and contents, or a photo by its contents wherever it is. Texts and other files with the same contents but different names, such as notes started from one template, are each added; the status bar says how many were already in the book. **Edit → Undo** removes what an import added.
- Removing a parameter file that is still assigned asks first and names where it is used. **Remove** clears those assignments and takes the file out of the book in one step; **Undo** restores the file and every assignment. Copied files stay in the package for Undo, and removing a link never touches the original.
- Once neither the book nor anything you can undo needs a copied file, usually after the book was opened again, the Assets window says so below its list: **files the book no longer uses**. Open it to see them, show them in Finder, or move them to the Trash. Nothing is moved by itself.

## Marks and filters

Photos from Lightroom Classic and Apple Photos bring the marks you gave them there: Lightroom's star rating, Pick or Reject flag and colour label, and Apple Photos' favourite heart. They show on the photo's thumbnail, in its Manage Assets row and Quick Look, and as **Rating**, **Flag**, **Color label** and **Favorite** in the Inspector. A rejected photo's thumbnail is dimmed, so it stands out before you place it. Marks follow the library within a few seconds, and ImageFlow never changes them. A photo copied into the book leaves its marks behind. Lightroom Classic needs plugin 1.3.0 for marks; with an older one, the **Assets → Photos → Lightroom Classic** menu offers to update it.

**Choose which marks show** in **Assets → Photos → Lightroom Classic** (**Show Stars**, **Show Flags**, **Show Color Labels**) and **Assets → Photos → Apple Photos** (**Show Favorites**) in the menu bar, or in the same submenus of the strip's **View** menu. Each menu is there while the book holds photos from that source. Colour labels are off at first; each book remembers your choice on this Mac.

**Filter the strip** with **Filter** beside **View**. It stays open while you combine filters, and the strip follows as you go; click elsewhere or press Escape to close it.

- **Placement:** **All**, **Unused** (not placed on a page; content set aside counts as unused) or **Used**.
- **Source:** when the photos come from two or more sources, pills for **In Book**, **Linked**, **Lightroom Classic** and **Apple Photos**. With any selected, only photos from those sources show.
- **Lightroom Classic photos:** a minimum rating (click a star; click it again for any rating), one flag choice (**Any**, **Picked**, **Not Rejected**, **Rejected**), and colour labels (any of those you select).
- **Apple Photos photos:** **Favorites only**.

**A source's filters apply to that source's photos only.** With four stars or more set, a Lightroom photo needs four stars, and every photo from Apple Photos, in the book or linked still shows; the section says so with *Photos from other sources stay visible.* To see only Lightroom's four-star photos, also select the **Lightroom Classic** source pill. Two sources' filters never hide each other's photos: four stars or more with **Favorites only** shows Lightroom's four-star photos and your Photos favourites together.

Each filter shows as a chip beside the tabs; a source's chips start with its icon, and their tooltip names the photos they apply to. Click **×** on a chip to remove that filter, or **Clear Filters** to remove all. While a filter is set, the **Filter** button is highlighted and the tab counts what it shows, as in **Photos 14/42**, and Quick Look steps through those photos only. Deselecting a source's pill sets its filters aside without losing them; they apply again when you select it or clear the Source filter. The Texts tab has its own placement and source filter. Filters last until the book is closed.

## Photos from Lightroom Classic

ImageFlow can lay out photos straight from a Lightroom Classic catalog without exporting them first. It shows the preview Lightroom keeps of a photo, and lays the photo out at its full size after Lightroom's crop, so resolution checks stay right. A change of title, caption or rating in Lightroom shows in the book within a few seconds.

**When you edit a photo in Lightroom's Develop module,** the book keeps showing it as it was, marked **Out of date**, and updates as soon as you switch to ImageFlow, or once you are back in **Library**. PDF export prints the photo as it is now either way, when it can render it from Lightroom. To update the picture without leaving Develop, or whenever a preview does not look right, choose **Refresh from Lightroom Classic** in the asset's menu; Lightroom then renders it. **Assets → Manage Assets…** has a button that refreshes every photo out of date.

**Install the plugin once.** In **Settings → Sources**, choose **Install Plugin** on the Lightroom Classic card. ImageFlow copies its plugin into Lightroom's Modules folder (`~/Library/Application Support/Adobe/Lightroom/Modules`). Quit and reopen Lightroom Classic if it is running. If **File → Plug-in Manager** in Lightroom lists ImageFlow as disabled, enable it there. Settings says when a newer plugin comes with an ImageFlow update; choose **Update Plugin** and reopen Lightroom. Plugin 1.1.0 is the first to hand over Lightroom's own previews; with an older one, Lightroom renders every preview, which takes much longer.

**Add photos**, either way:

- In Lightroom, select photos and choose **File → Plug-in Extras → Send to ImageFlow** (also in **Library → Plug-in Extras**). They go into the book in front in ImageFlow; if no book is open, ImageFlow asks for one.
- In ImageFlow, choose **Assets → Import Selected from Lightroom Classic…**. It says how many photos are selected in Lightroom and adds them once you confirm. The photos appear at once, and their previews follow while you work; the status bar counts them.

Videos are left out. A photo the book holds already is not added again, and **Edit → Undo** removes what an import added. A Lightroom photo takes its title, caption and credit (Lightroom's copyright, else its creator) from Lightroom; whatever you type in the Inspector wins, and **Revert to the source’s title** (or caption, or credit) goes back to Lightroom's. ImageFlow never writes into the catalog.

**To find a photo in Lightroom,** choose **Show in Lightroom Classic** in the asset's menu, or in the menu of a placed photo. Lightroom comes to the front with the photo, or all the photos you selected, selected. If it is in Develop, it stays there and opens the photo, with the others selected in the filmstrip; otherwise it shows Library's grid. It keeps the folder or collection it shows when that has them all, and switches to All Photographs otherwise. A photo that a filter or a collapsed stack hides cannot be selected; ImageFlow says so. This needs plugin 1.2.0.

**When Lightroom is not running**, or another catalog is open, the photos show as **Offline** and are drawn from their last preview. Choose **Open Lightroom Classic** in the asset's menu or at the bottom of **Assets → Manage Assets…**; the photos come back once the plugin connects. A photo removed from the catalog shows as missing.

**Export.** A PDF export has Lightroom render the photos you placed at full size first, and reuses those renders until a photo changes. While Lightroom is not running it uses their previews, marks those pages ORIGINAL UNAVAILABLE and asks you to confirm a proof. **Copy into Book…** renders the photos you choose and makes them the book's own files.

The plugin and ImageFlow talk only on this Mac: ImageFlow listens on the loopback address with a key that only your user account can read, and nothing else on the network reaches it.

## Photos from Apple Photos

Drag photos from the Photos app onto the photo strip, onto Manage Assets, or onto a photo box, or choose **Assets → Import from Photos…** and pick them in the photo picker (it searches, and keeps the order you pick in). ImageFlow links them: it does not copy them, and edits you make in Photos, a crop or an adjustment or **Revert to Original**, show in the book within a second or two. A caption you write in Photos becomes the photo's caption (macOS 27 and later); whatever you type in the Inspector wins.

**The first time**, macOS asks whether ImageFlow may read your Photos library. ImageFlow never changes the library. If you declined, choose **Allow Access to Photos…** in the asset's menu, at the bottom of **Assets → Manage Assets…**, or on the Apple Photos card in **Settings → Sources**: macOS asks only once, so these open **System Settings → Privacy & Security → Photos**.

**iCloud Photos.** With **Optimize Mac Storage**, most photos are not on the Mac. ImageFlow downloads what it needs: a preview of each photo you add (about a second each), and at export the full-size photos you placed (a few seconds each). Without a connection those photos show as **Offline**, drawn from their last preview, and a PDF export marks them ORIGINAL UNAVAILABLE.

**Show in Photos** in an asset's menu opens Photos at the photo.

**Export** prints each placed photo as Photos renders it now, at full size, and reuses it until the photo changes. HEIC and RAW photos work, because Photos does the rendering. **Copy into Book…** makes the photos you choose the book's own files; they no longer follow Photos.

Apple Photos needs macOS 15.2 or later. Only still photos can be linked. A synced book shows its Photos photos from their previews on another Mac, and prints them there when that Mac has the same iCloud Photos library.

## Save a copy

**File → Duplicate…** creates a copy. **Include all files** in the save panel, checked by default, copies linked files into it for portability. Uncheck it to preserve links. Missing originals are reported.

## Edit files externally

ImageFlow reloads photos, Markdown and template files after changes on disk. **Edit in Default App** in the text Inspector opens a text's Markdown file in your default editor. External file edits are separate from the book's Undo history.

A linked text or file that is renamed where it is, as Obsidian does when you rename a note, is followed to its new name: the book links the new file, and nothing needs to be located. ImageFlow looks for the file itself, not for another file with the same name. A file that was deleted, replaced by a copy or moved to another disk stays missing; locate it as usual.

## Texts from Obsidian

An Obsidian vault is a folder of Markdown files, so its notes are linked like any text: uncheck **Assets → Copy Imported Files into Book** and import them, or drop them on a text box. Edits in Obsidian show in the book as you save them.

A note imported from a vault is marked as written in Obsidian's syntax: the Inspector shows **Syntax: Obsidian**. That stays with the text when you copy it into the book or open the book on another Mac, so it prints the same everywhere. Any other text is plain Markdown, where `[[…]]`, `==…==` and `%%…%%` print as typed. Change **Syntax** in the Inspector for a note you exported from Obsidian before importing it, or to turn the syntax off.

- **Header:** a note's properties are its YAML header. Its `title` heads the text's tile in the Texts tab and names it in menus, its `date` tells days apart in menus, and templates read the fields they understand (see [Text metadata](../template-api/boxes-and-elements.md#text-metadata)). A property that holds a list of objects, such as the starter's `places`, shows as raw JSON in Obsidian's Properties view and can be edited in source mode; ImageFlow reads it either way.
- **What prints**, for a text in Obsidian's syntax: a link `[[Sagres]]` prints as *Sagres*, and `[[Sagres|the cape]]` as *the cape*. Embeds such as `![[IMG_1234.jpg]]` and comments `%%…%%` are left out, so a comment is a good place for notes to yourself. A highlight `==…==` prints marked, and a callout `> [!note] Title` as a quote with its title, without the marker. How marks and callouts look is up to the template.
- **Open in Obsidian:** a linked text inside a vault offers **Open in Obsidian** in its menu, the Inspector and its box's menus. It opens the note in Obsidian, which needs to know the vault: open it there once first. It takes the place of **Edit in Default App** for that text.
- **Renaming:** renaming a note keeps it in the book (above). After moving a note to another folder of the vault, choose **Locate…** for it.

## Book trust and template network access

A book's `template/` folder contains code, and some templates declare HTTPS sites they connect to—for example, to draw map tiles. Only open and trust books from people you trust.

- **Books you create here** from a built-in template, a template with no declared sites, or an imported template whose sites you already approved start trusted on this Mac. Books downloaded from your own iCloud sync library also arrive trusted.
- **Books from elsewhere** whose template connects to the internet ask once before loading remote content (**Trust This Book** / **Not Now**), listing every site the template declares. Trusting a book lets its template reach its declared sites on this Mac without asking again; if its template later adds a new site, ImageFlow records it and shows a notice.
- **Sync requires trust:** an untrusted book never syncs on its own. Starting sync on one asks once whether to trust it first.
- **Withdraw trust:** choose **Book → Template → Stop Trusting This Book’s Template…** to revoke trust for the open book. Maps and other remote pictures stop drawing until you trust the book again, and syncing stops for that book on this Mac (other Macs keep syncing it).

Trust is remembered on this Mac, never saved inside the book package. To review or manage network permissions for templates in your library, open **Window → Templates** (see [Template library](templates.md)).

## Sync between Macs

Books sync between your Macs through iCloud, set up once per Mac in **Settings → Sync**. See [Syncing books between Macs](sync.md).
