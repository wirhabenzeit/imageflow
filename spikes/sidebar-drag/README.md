# Sidebar drag

Can the list of sheets in the native app's sidebar be SwiftUI alone? This tries the hardest part of it, the drag: a sheet between others, a page onto the page beside it, and scrolling while the pointer rests at an edge. The app's own `ThumbnailSidebar` stands beside it on the same book, so the two can be compared by hand.

```sh
swift run -c release SidebarDrag [FOLDER]   # FOLDER has a PNG for each sheet, such as a book's folder in ~/Library/Caches/ch.wirhabenzeit.imageflow/previews. It is copied and not changed.
./check.sh [FOLDER]                         # it drags by itself, in half a minute
```

Without a folder there are 43 drawn sheets. `check.sh` takes the focus for half a minute, as SwiftUI gives no drag to an app that is not the active one. Where it cannot be active, only the model is checked, which it says.

## How it works

- One `DragGesture` on the whole list, not on the tiles: only tiles in sight exist, and a drag would end with a tile that scrolls away. It is no drag of the system, as nothing outside the list takes a sheet.
- `SheetListLayout` works out the place of every sheet, so a drop needs no view. `SheetListModel` has the drag and the rules, which are those of `ThumbnailSidebar`. The window's pointer is never asked for.
- The pointer is read by the dragged picture alone, so a step of it draws no tile anew.
- A `TimelineView` that runs only while the pointer is at an edge scrolls the list.

## Found so far (2026-12-29, macOS 27.3)

- **`ScrollPosition` can hang the app.** When a second `scrollTo(y:)` comes before the first is shown, SwiftUI writes the two (or more) back into the binding in turns, for ever. So the model sends one, and the next only when the list says that it has scrolled.
- The picture that is dragged must not be in the list, or the pane of the sidebar cuts it off. It is an overlay of the whole window here. In the app, whose panes are an `NSSplitViewController`, this would be one `NSHostingView` above the split view that lets clicks through. That was not tried. The picture still ends at the edge of the window, unlike a drag of the system.
- Moving, swapping, the cover that stays, the Escape key during a drag and scrolling at an edge do what they should, with mouse events that the check sends to the window.
- Scrolling at an edge missed no frame in 4 seconds on a 60 Hz display, with 43 sheets and with 430: the longest was 16.7 ms. This is the time between the updates of the `TimelineView`, so it says that the main thread keeps up, not what the display showed. A 120 Hz display was not tried.

Not tried yet: how it feels by hand, with a mouse and a trackpad. Left out: selecting several sheets, menus, the shortcuts for moving, the compact rail, and what VoiceOver needs beyond names.
