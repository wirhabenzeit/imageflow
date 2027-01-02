# The lists beside the system's own

The sidebar's list of sheets and the asset strip place their own tiles (`SheetListView`, `AssetTilesView`). SwiftUI has both kinds of list ready: `List(selection:)` with `.onMove`, and a `LazyHStack` with pinned section headers.
This is a comparison of the two, made once in January 2027 for [#817](https://github.com/wirhabenzeit/imageflow/issues/817), and what was decided.

**Decision: both lists stay.** The system's are not faster where it matters, and each would lose something the app needs. The comparison showed what the app's own lists lacked for VoiceOver, which they have now.

## How it was measured

`mac/Tests/UITests/ListComparisonTests.swift` has the prototypes and the measurement. Nothing of them is in the app. It is skipped unless asked for:

```sh
IMAGEFLOW_LIST_MEASURE=1 swift test --package-path mac -c release -Xswiftc -enable-testing --filter ListComparisonTests
```

- The book has 300 sheets, each with a picture of its own of 840 × 560 pixels (one in ten upright, 400 × 560), and 1,500 photos in groups of 40. All are generated.
- The lists are 220 × 800 and 1,100 × 150 points, in a window that is on the screen but all but transparent. What is counted is the time of the main thread from a change until the window is laid out, drawn and handed to
  Core Animation. Not counted: what the render server and the GPU do after that, and pictures that are decoded in the background.
- A scroll goes through the whole list in steps of 120 points, as a fast flick does.
- On a Mac with M6 and macOS 27.3, a release build, three runs. The table has the median run; the medians of the runs lie within 0.1 ms of each other for anything that takes less than 5 ms.

## The sidebar

| | `SheetListView` | `List(selection:)` |
| --- | --- | --- |
| First shown | 19 ms | 28 ms |
| Another sheet selected, median / 95% / most | 0.6 / 1.1 / 3.6 ms | 1.8 / 4.9 / 11.4 ms |
| A new picture of one sheet | 1.6 ms | 1.9 ms |
| A sheet moved by ten places | 1.4 ms | 2.0 ms |
| To sheet 200 | 17 ms | 33 ms |
| A step of scrolling, median / 95% / most | 1.3 / 1.8 / 8.7 ms | 1.0 / 2.2 / 6.2 ms |
| Steps over 8.3 ms (a frame at 120 Hz), of some 410 | 0–1 | 0 |
| Length of the list as it opens, and after it was scrolled through | 49,610 and 49,610 points | 16,796 and 49,910 points |

Both are fast enough. The list of the system scrolls a little lighter, and selects and jumps slower.

What tells them apart is what they can do. This is from the code, the interfaces and the prototype, and was not measured:

| | `SheetListView` | `List(selection:)` |
| --- | --- | --- |
| Keys | Arrows, ⇧, Home, End, Page Up and Down, ⌘A, by `ThumbnailSidebar` and the menus | Its own, which would have to be kept from the keys of the menus |
| Several selected | The cover only alone; ⇧ keeps the sheet it began from | A set that takes any row: the rule of the cover has to be put back after the fact |
| Reordering | The gap is marked only where the sheet may go: one that has to stay is never passed | `.onMove` offers every gap. What is not allowed can only be undone after the drop |
| Swapping pages | A drag of half a sheet onto the other half | Not possible in the same drag |
| Scrolling during a drag | At the edges, by the app (`tick`), for the same drag | The system's |
| Where a sheet is that is not made | Known for all (`SheetListLayout`) | Estimated until a row was in sight, as its length shows |
| Menus | Of the sheet under the pointer, which is selected first; the canvas has the same menu | `.contextMenu(forSelectionType:)`, a second way for the same menu |
| VoiceOver | Buttons, all of them while VoiceOver is on | An outline with rows, which says by itself which row of how many |

The last row is where the system's list is better: VoiceOver knows a table, and has commands for it. Against it stand the swap of pages and the rules of the order, which are what the sidebar is for.

## The strip

| | `AssetTilesView` | `LazyHStack`, pinned headers |
| --- | --- | --- |
| First shown | 8 ms | 13 ms |
| A step of scrolling, median / 95% / most | 0.1 / 0.9 / 5.3 ms | 0.5 / 0.6 / 3.6 ms |
| Length as it opens, and after it was scrolled through | 232,428 and 232,428 points | 200,226 and 202,935 points |

The lengths differ from each other as the prototype has other gaps. What matters is that the second one changes.

- **Headings.** A pinned header of a `LazyHStack` stands in the row, before its tiles, and covers them as it sticks. Those of the strip lie above their groups, so none takes room from the photos.
- **Dragging onto the canvas.** The drag is AppKit's (`AssetTilesHost`), with each tile in sight at its place; selected ones that are not in sight come along below. It asks `AssetTileLayout` where a tile is, which also
  says what the button went down on. A lazy stack could do this too, with the place of every tile reported by the tile itself and kept in step with the scroll.
- **The middle stays** while the strip gets another height or becomes the compact row (`AssetStripCentre`). That needs the places of all tiles before they are made.

## What VoiceOver has now

The lists offer as actions what until now took a drag, or a key held down with a click:

- **A sheet**: Move Up, Move Down, Move to Start, Move to End and Swap Pages, as far as the rules of the book allow each, and Add to Selection or Remove from Selection.
- **An asset**: Add to Selection or Remove from Selection, beside Place on Current Spread.
- **The heading of a group** is a heading, so the rotor goes from group to group. Pressing it still selects the group.

`ControlStateTests` reads these from the views as the system does and carries them out.

## What this does not say

- Nobody has listened to either list with VoiceOver. The tests see what the views tell the system, not what is said, in which order, or how it is to work with.
- The pointer was not driven: no drag of either list was timed.
- Memory was not compared. The first list of a run pays for what both have in common, so the numbers the test prints for it say little.
- A Mac with an older chip or a display at 60 Hz was not tried.

It is worth looking again if `List` learns to refuse a gap while dragging, or if the sidebar no longer swaps pages by a drag.
