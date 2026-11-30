# The workspace

## Toolbar and menus

The title bar shows the document name and icon, Undo, Redo and Export. Command-click the name to see its location.

| Menu | Commands |
| --- | --- |
| ImageFlow | About ImageFlow, Check for Updates…, Restart to Update, Settings… ⌘, |
| File | New Book… ⌘N, Open… ⌘O, Open Recent, Close Window ⌘W, Duplicate… ⇧⌘S, Rename…, Move To…, Revert To (Last Opened, Reload from Disk), Export PDF… ⌘E, Export Proof… ⌥⌘E, Sync (see [Syncing books between Macs](sync.md)), Show in Finder |
| Edit | Undo ⌘Z, Redo ⇧⌘Z, Cut, Copy, Paste, Delete, Select All |
| Book | New Spread ⇧⌘N, Duplicate Spread ⌘D, Delete Spread ⌫, Move Up ⌥⌘↑, Move Down ⌥⌘↓, Swap Pages, Check Book ⇧⌘K |
| Assets | Import… ⇧⌘I, Import Selected from Lightroom Classic…, Import from Photos…, Manage Assets…, Copy Assets into Book |
| Templates | Manage Templates…, Rebuild Template Dependencies, Stop Trusting This Book’s Template… |
| View | Show/Hide Sidebar ⌃⌘S, Show/Hide Inspector ⌥⌘I, Show/Hide Assets ⌥⌘3, Vertical, Grid, Columns, Show Guides, Show Cover, Zoom In ⌘+, Zoom Out ⌘−, Actual Size ⌘0, Zoom to Fit, Sort Photos By, Group Photos, Show Capture Time, Show Source Indicators, Presentation ⇧W, Present from Beginning ⌥⇧W |
| Window | Welcome to ImageFlow ⇧⌘1, Minimize, Zoom, Bring All to Front |
| Help | ImageFlow Help, Connect an Agent…, Template Authoring Guide |

In a book with a cover, **Export PDF…** reads **Export Cover PDF…** while the cover is selected and **Export Content PDF…** otherwise. While the book holds photos from Lightroom Classic or Apple Photos, **View** also has a submenu for that source's marks.

Text fields use the system's text Undo. Other edits use the book's Undo history.

## Panels and assets

The sidebar, on the left, holds the spread list and book settings. The Inspector is on the right. Toggle them with the toolbar buttons or **View → Show/Hide Sidebar** (⌃⌘S) and **Show/Hide Inspector** (⌥⌘I).

The Assets strip at the bottom holds the book's assets in its **Photos**, **Texts** and **Files** tabs. Toggle it with **View → Show/Hide Assets** (⌥⌘3). **Files**, shown when the template has file parameters or the book holds files, is a plain list of those files, such as GPX tracks, each with its macOS document icon. It has the same search, filters and actions as **Assets → Manage Assets…**, which lists every asset, and **Import…** or a drop from Finder adds files of the types the template accepts. Select an asset and press Space, or double-click it, for Quick Look. **View → Sort Photos By** and **Group Photos**, in the menu bar or the strip's **View** menu, control the photo list, and **Filter** narrows it, for instance to unused photos or to Lightroom photos of four stars or more (see [Marks and filters](books-and-sources.md#marks-and-filters)).

Drag dividers to resize panels. With a divider focused, use arrow keys to resize or Home to reset; double-clicking also resets it. Sizes are remembered on this Mac.

## Canvas and presentation

**View → Vertical** stacks spreads in one column. **Grid** uses one to four columns, selected under **View → Columns**. **View → Show Guides** toggles guides. **View → Show Cover** shows or hides the cover's sheet on the canvas and in the spread list; a hidden cover is still checked and exported, and going to one of its Book check findings shows it again. Each book remembers its canvas layout and whether its cover shows on this Mac.

The canvas starts in **Fit**, centred with vertical scrolling. Pinch over the paper, use the **− / +** controls at the lower right, or press **⌘− / ⌘+** to zoom temporarily. The percentage is relative to Fit. When enlarged, scroll in either direction with the trackpad, or hold **Space** and drag to pan with a mouse. **Return to Fit**, **View → Zoom to Fit**, or **Escape** while the canvas is focused restores the fitted view and the reading position where zoom began. Escape closes an open editor first. Zoom is not saved with the book. While cropping a photo, pinching over it continues to adjust that photo's crop.

Choose **View → Presentation** (⇧W) to present from the current spread, or **Present from Beginning** (⌥⇧W). A book with a cover layout starts with its exterior cover, which also opens the presentation when the cover is selected. Presentation opens a separate fullscreen window on the editor's display. Changes saved meanwhile, by you or an agent, show in it as they render. Pinch, or press **⌘+ / ⌘−**, to enlarge the spread on screen; while enlarged, scroll with two fingers or drag to pan, and a click no longer turns the spread. **⌘0**, a double-click or **Escape** shows the whole spread again, and each spread you turn to opens whole. When the spread is whole, a two-finger horizontal swipe or a click on either half turns it. Press **?** to list all presentation keys. Escape or Close Window dismisses it and returns to the last viewed spread. Closing the book closes its presentation; starting from another book switches to that book.

## Appearance

**ImageFlow → Settings…** (⌘,) opens settings. Under **General**, choose Light, Dark or System. This changes the app's appearance; book pages and PDFs keep the template's colours.

For automatic update checks, Stable/Beta channels and **Restart to Update**, see [Updates](getting-started.md#updates).
