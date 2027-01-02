# Native Mac app: UX decisions from the Electron comparison (2026-12-18)

Decided with the user while comparing the native shell (`mac/`) side by side with the Electron app. "Electron" refers
to the React app in `src/` (reference implementation). Native idioms may differ deliberately; where a decision says
"like Electron", match its behavior and information, not necessarily its pixels.

## A. Sidebar (`ThumbnailSidebar`, `SidebarController`)
1. Labels: page numbers plus the spread's layout name / title, like Electron ("2–3 Full-bleed photo / Contents",
   "1 Photo title"). No pixel sizes.
2. Cover: its own first entry ("Cover · <layout or 'Choose a layout'>"), in expanded and compact modes.
3. Header: book title and "32 pages · 17 spreads" instead of "Sheets · 17". Remove the header's undo/redo (the
   toolbar has them).
4. Quick-action buttons stay (user wants them): add, duplicate, move up, move down, delete, as a row of compact icon
   buttons under the header like Electron's "Spreads" row. Also offer the same actions in a right-click menu.
5. Keep native: rounded thumbnails, accent selection.
6. Book settings: a folding "Book settings" section in the sidebar below the header, like Electron, with the book's
   parameters (reuse the inspector's parameter controls).
7. Compact sidebar: keep as is (cover appears as first thumbnail).

## B. Inspector (`LayoutPickerView`, `InspectorController`, `ParameterInspectorView`)
1. Layout grid: spread layouts twice as wide as single-page layouts (Electron's 4-column grid, spreads span 2),
   because it is semantically meaningful.
2. "On this spread": a new folding section under Layout listing the spread's texts and photos with their values, like
   Electron; clicking an item selects it on the canvas.
3. "Parameters" becomes a folding section too (all sections fold alike, fold state persisted).
4. Keep native: card style, accent frame on the current layout.
5. Compact inspector: below the layout column, the "On this spread" items as small icons after a divider (click
   selects on canvas). In the single column, page previews keep the column width but at their real (half-height)
   shape relative to spreads.

## C. Asset strip (`mac/Sources/MacViews/Assets/*`)
1. Tiles (expanded and compact): no card; the photo fills the tile edge to edge with rounded corners and the
   selection ring. No text under photos. Use-count badge ("3×") top right. Page list moves to the tooltip and the
   context menu's Show Placements.
2. Source icon badge only when the book's photos come from more than one source (and behind View > Show Source
   Indicators, see 9).
3. Files tab (GPX and other files), like Electron.
4. Import… button stays in the bar (import itself is being built separately).
5. Bar: smaller controls matching the window; search field narrower and shrinkable; remove the close (×) button
   (panel modes cover hiding).
6. Search stays in the bar on every tab with per-tab counts; match titles, file names, excerpts, and Lightroom/Photos
   keywords and captions.
7. Text cards: preview fills the card in the book's serif face with the heading inline in bold (Electron style);
   footer as one plain line "620 words · Pages 6–7, 14–15" (no pill, never truncating the word count); file name
   small under the title; a pencil button to edit the text (in-app editor if one exists, else default app); a
   "New Text" button in the bar on the Texts tab.
8. Filter: an `NSPopover` that stays open while combining filters (placement segmented control, star rating, flags,
   colour swatches, sources), Clear Filters at the bottom, no Done button. Active filters as removable chips in the
   bar ("Unused ×"), replacing the separate clear button. Empty state stays centred.
9. View menu: keep flat sections; add group by time gap (30 min, 2 h, 6 h, Custom…); add Show Source Indicators
   (once photos come from several sources); keep Larger/Smaller Thumbnails (⌘= / ⌘−).
10. Day grouping: a small heading above each group with the photo count ("Sat 22 Mar · 1 photo"), like Electron,
    instead of the side column.
11. Capture time: a small badge on the photo's bottom-left when Show Capture Time is on; time only when grouped by day.
12. Context menu (photo): add Remove from Book (undoable, confirm if placed); source items (Show in Lightroom/Photos,
    Refresh, Locate…, Retry) come with import. Keep "Quick Look “Name”".
13. Context menu (text): add Rename… (linked texts: "Copy into Book First" rule from Electron), Remove from Book, and
    "Edit Text" at the top; keep Edit in Default App; same order as the photo menu apart from text-only items.
14. Size: always one row. The slider sets the tile height and the strip's height follows it (smaller thumbnails =
    more canvas). Compact (72 pt) remains the minimum.

## D. Toolbar, status bar, zoom (`WindowToolbar`, `StatusBarView`, `BookWindowController`)
1. Panel buttons (sidebar, assets, inspector): click toggles; a small menu arrow opens Expanded / Compact / Hidden.
2. Export PDF button with a menu (content PDF / cover PDF for books with a cover), spinner + cancel while exporting;
   needs export in the native document service.
3. Focus Mode button: hides all three panels and restores their previous modes.
4. Presentation: later.
5. Keep native: glass groups, divider-aligned tracking separators, icons only. Not customizable: the separator, or a button
   moved past it, would stand over the wrong panel (docs/development/native/documents-and-window.md, "The bars of the window").
6. Status bar: drop the "Spread N ·" prefix (position shown on the right); show the "Click a photo or text to edit"
   hint only while nothing is selected; add the book check badge (issue count, click lists findings; needs the check
   pipeline in the native service); keep the "Temporary copy" notice until real saving; no sync/agent status yet.
7. Zoom: the percentage is relative to print size — 100% shows pages at their physical print size on the current
   display (CGDisplayScreenSize mm vs. points, recomputed when the window changes screen; fall back to 72 pt/inch
   and mark approximate when the display reports no size). Shows "Fit" while fitted; otherwise the percentage in
   the accent colour, click returns to fit. Plain − and + icons. View menu: Actual Size ⌘0, Zoom to Fit ⌘9.

## Process
- For every changed element, produce a side-by-side screenshot against Electron and note differences.
- Expensive subtasks run on OpenCode (GLM 5.3 / DeepSeek flash).

## E. Round 2 — sidebar
1. Book settings stay template-driven (document-scope parameters, already so). Add the Format selector above them,
   listing the template's `formats` (hidden when the template has one fixed format), as in Electron.
2. Spread names are template-driven: use the layout's render `title` (e.g. "The coast", a calendar month) when the
   last render gave one, else the layout label (App.tsx `label(i)`).
3. Selected row: blue page number and dark name on a light selection, like Electron; no white-on-light-blue.
4. Cover: when the template offers a cover, the book always contains one (default cover layout), possibly empty;
   no "Choose a layout" placeholder. Export of an empty cover is fine. Applies to Electron too (shared model).
   Remove the gap under the cover tile.
5. Sidebar context menu: add Move to Start / Move to End and Change Layout (as Electron).

## F. Round 2 — inspector
1. "On this spread" lists texts too (inline-edited ones included), with an "Aa" tile and value or "Empty", like Electron.
2. Map previews (Map, Inset map) render their tiles in the layout picker, not a blank fill.
3. No height cap on the layout grid: the whole inspector scrolls, like Electron.
4. Parameters show only this spread's settings; document-scope (book) settings live only in the sidebar.
5. Compact: thin frames (selection ring only), so more previews fit.
6. Keep names inside the cards (native); make the edit pencil on "On this spread" rows visible or drop it.

## G. Round 2 — toolbar, status bar, book check
1. Export gets a visible menu arrow (content PDF / cover PDF), like Electron.
2. "Fit" in normal label colour, not the disabled grey.
3. Assets toggle uses the bottom-panel symbol, consistent with the sidebar/inspector toggles.
4. Book check popover: opaque background (no see-through glass); keep its explanatory text and per-place links;
   add ‹ › to step through findings on the canvas.
5. Inspector toggle flush right (flexible space after the inspector tracking separator), as in Xcode. Check that
   export/focus/assets stay left of the separator and the inspector section still tracks the divider.
