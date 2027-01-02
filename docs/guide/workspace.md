# The workspace

## Toolbar and menus

Command-click the document name in the title bar to see its location. The toolbar has the Sidebar button, Undo, Redo and zoom on the left, with Presentation, Export, Focus Mode and the Assets and Inspector buttons on the right.

| Menu | Commands |
| --- | --- |
| ImageFlow | About ImageFlow, Check for Updates…, Restart to Update, Settings… (⌘,), Connect an Agent… |
| File | New Book… ⌘N, Open… ⌘O, Open Recent, Close Window ⌘W, Duplicate… ⇧⌘S, Rename…, Move To…, Show in Finder, Revert To (Last Opened, Version on Disk), Export PDF… ⌘E, Export Proof… ⌥⌘E, Print… ⌘P, Sync (see [Syncing books between Macs](sync.md)) |
| Edit | Undo ⌘Z, Redo ⇧⌘Z, Cut, Copy, Paste, Delete, Select All, Find (Find… ⌘F searches the assets, or the text in a Markdown editor; Find Next ⌘G, Find Previous ⇧⌘G in Markdown editors) |
| Book | New Spread ⇧⌘N, Duplicate Spread ⌘D, Delete Spread ⌫, Move Up ⌥⌘↑, Move Down ⌥⌘↓, Move to Start, Move to End, Swap Pages ⌥⌘S, Check Book ⇧⌘K, Template (Rebuild Template Dependencies, Stop Trusting This Book’s Template…) |
| Assets | Import… ⇧⌘I, Import Selected from Lightroom Classic…, Import from Photos…, Copy Imported Files into Book, Photos (sorting, grouping and indicators), Manage Assets… |
| View | Show/Hide Sidebar ⌃⌘S, Show/Hide Inspector ⌥⌘I, Show/Hide Assets ⌥⌘3, Sidebar, Inspector and Assets (Expanded, Compact, Hidden), Focus Mode ⌥⌘0, Canvas Layout (Vertical, Grid, Columns), Show Guides, Show Cover, Actual Size ⌘0, Zoom to Fit ⌘9, Zoom In ⌘+, Zoom Out ⌘−, Presentation ⇧W, Present from Beginning ⌥⇧W |
| Window | Minimize, Zoom, Welcome to ImageFlow ⇧⌘1, Assets ⌃⌘2, Templates ⌃⌘3, Synced Books ⌃⌘4, Bring All to Front |
| Help | ImageFlow Help, Keyboard Shortcuts, Template Authoring Guide, Report an Issue…, Show Sync Log, Acknowledgements |

In a book with a cover, **Export PDF…** reads **Export Cover PDF…** while the cover is selected and **Export Content PDF…** otherwise. While the book holds photos from Lightroom Classic or Apple Photos, **Assets → Photos** also has a submenu for that source's marks. **Presentation** is unavailable while an editor is open on the page, and **Stop Trusting This Book’s Template…** applies only to a book you trust. **File → Sync** controls the current book. **Window → Synced Books** shows all books or opens Sync settings for first-time setup.

**Window → Assets** opens the current book’s asset browser. **Window → Templates** and **Window → Synced Books** are available even with no book open. Welcome also links to both libraries. Commands that change what the book window shows, or ask a question in it, are available only while the book window is in front.

Text fields use the system's text Undo. Other edits use the book's Undo history.

## Panels and assets

The Sidebar, Inspector and Assets each show in one of three modes. The compact Inspector is a narrow rail of the layout previews and, below them, what is on the spread: click one to switch layout or to edit it, and rest on one to see its name. Drag a panel’s edge to switch between them: past the panel’s smallest size it snaps to Compact, and further towards the window’s edge it hides. A hidden panel leaves a narrow bar with an arrow at its edge. Drag that bar, or the inner edge of a compact panel, the other way to bring the panel back, or right-click any of them to choose a mode. Each panel’s toolbar button shows its mode: click it to show or hide the panel, or click the arrow beside it to choose a mode. **View → Sidebar**, **Inspector** and **Assets** offer the same choices. In a narrow window the toolbar leaves out the arrows and the Assets button. ImageFlow remembers these choices on this Mac.

- **Expanded** keeps the panel open at its saved size.
- **Compact** keeps miniature spreads or a thin asset strip in view. You can select and drag thumbnails directly.
- **Hidden** leaves only a narrow bar with an arrow at the edge.

Click a compact panel’s inner edge or a hidden panel’s bar, or rest the pointer on the bar, to reveal the full panel. Drag either one to change the panel’s mode instead.

A temporary panel floats over the book without shifting the page. Move away to let it close. To keep it, click its edge or use **Pin**, or drag its edge to keep it at a size of your choice. Click the Focus Mode button in the toolbar, or press **⌥⌘0** for **View → Focus Mode**, to hide all three panels together. In Focus Mode, **Pin** keeps just that panel open and **Show in Assets** reveals the strip at its previous size. Press **⌥⌘0** again to restore the previous arrangement.

The sidebar, on the left, holds the spread list and book settings. The Inspector on the right shows the layout gallery and settings for the selected page or spread. Select a photo, Markdown box or editable element to see its controls. When the Inspector is hidden, editing controls remain available on the canvas. Toggle them with the toolbar buttons or **View → Show/Hide Sidebar** (⌃⌘S) and **Show/Hide Inspector** (⌥⌘I).

The Assets strip at the bottom holds the book's assets in its **Photos**, **Texts** and **Files** tabs. Toggle it with **View → Show/Hide Assets** (⌥⌘3). **Files**, shown when the template has file parameters or the book holds files, is a plain list of those files, such as GPX tracks, each with its macOS document icon. It has the same search, filters and actions as **Assets → Manage Assets…**, which lists every asset, and **Import…** or a drop from Finder adds files of the types the template accepts. Select an asset and press Space, or double-click it, for Quick Look. **Assets → Photos → Sort Photos By** and **Group Photos**, in the menu bar or the strip's **View** menu, control the photo list. On the **Texts** tab the strip's **View** menu has **Sort Texts By**: **Name**, or **Import Order**, the order the texts were added in. **Filter** narrows the list, for instance to unused photos or to Lightroom photos of four stars or more (see [Marks and filters](books-and-sources.md#marks-and-filters)).

Drag dividers to resize panels. Each window keeps its own sizes, and a new window starts with those of the window you arranged last. Double-click the edge above the assets for its usual height. When **Keyboard navigation** is on in System Settings, press Tab to reach that edge, then use the up and down arrow keys to resize, collapse or hide the strip, or Home to reset it. VoiceOver can adjust it, too.

## Canvas and presentation

**View → Canvas Layout → Vertical** stacks spreads in one column. **Grid** uses one to four columns, selected under **Canvas Layout → Columns**. **View → Show Guides** toggles guides. **View → Show Cover** shows or hides the cover's sheet on the canvas and in the spread list; a hidden cover is still checked and exported, and going to one of its Book check findings shows it again. Each book remembers its canvas layout and whether its cover shows on this Mac.

The canvas starts in **Fit**, centred with vertical scrolling. Pinch over the paper, use the **− / +** controls beside Redo, or press **⌘− / ⌘+** to zoom temporarily. The percentage is relative to Fit. When enlarged, scroll in either direction with the trackpad, or hold **Space** and drag to pan with a mouse. **View → Actual Size** (⌘0) shows the selected spread at its actual size. Click the percentage to restore the fitted view and the reading position where zoom began. You can also choose **View → Zoom to Fit** (⌘9) or press **Escape** while the canvas is focused. Escape closes an open editor first. Zoom is not saved with the book. While cropping a photo, pinching over it continues to adjust that photo's crop.

Choose **View → Presentation** (⇧W) to present from the current spread, or **Present from Beginning** (⌥⇧W). A book with a cover layout starts with its exterior cover, which also opens the presentation when the cover is selected. Presentation opens a separate fullscreen window on the editor's display. Changes saved meanwhile, by you or an agent, show in it as they render. Pinch, or press **⌘+ / ⌘−**, to enlarge the spread on screen; while enlarged, scroll with two fingers or drag to pan, and a click no longer turns the spread. **⌘0** or **⌘9**, a double-click or **Escape** shows the whole spread again, and each spread you turn to opens whole. When the spread is whole, a two-finger horizontal swipe or a click on either half turns it. Press **?** to list all presentation keys. Escape or Close Window dismisses it and returns to the last viewed spread. Closing the book closes its presentation; starting from another book switches to that book.

## Appearance

**ImageFlow → Settings…** (⌘,) opens settings. Under **General**, choose Light, Dark or System. This changes the app's appearance; book pages and PDFs keep the template's colours.

For automatic update checks, Stable/Beta channels and **Restart to Update**, see [Updates](getting-started.md#updates).

## Notifications

Turn on **Settings → General → Notify when long work ends** to hear from ImageFlow while you work in another app: when an export, a proof to print, a download or a sync that took a while ends, fails or needs an answer from you. It is off at first, and macOS asks for your permission when you turn it on. Notifications don't name the book. Click one to return to ImageFlow.
