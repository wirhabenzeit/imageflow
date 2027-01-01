# Editing a book

## Spreads

Add, duplicate, move or delete spreads from the spread list in the sidebar or the **Book** menu. Drag a thumbnail to an insertion line to reorder, or use ⌥⌘↑ / ⌥⌘↓. Single-page book ends stay in place. Moves can be undone.

To act on several spreads at once, Shift-click or Command-click them in the spread list. With multiple spreads selected, the sidebar toolbar, **Book** menu and right-click menu move them together (**Move Up**, **Move Down**, **Move to Start**, **Move to End**), duplicate them (**Duplicate N Spreads**) or delete them (**Delete N Spreads**). Each action is one undoable step. Single-page book ends cannot be duplicated or moved out of their end position.

**New Spread** adds an empty spread after the selected one, in the same layout: the same spread layout, or for a spread shown as two pages, the same two page layouts. A single opening or closing page is not repeated. Where the selected layout does not fit, the new spread takes the template's first layout that does.

Select a spread to choose its layout and settings in the Inspector. **On this spread** lists its content. **Set aside** holds content from previous layouts, ready to restore when you switch back.

## Independent pages

The Photobook starter uses spread layouts only for a photo across the fold (Panorama and Chapter opener) or a full-spread Map. Contents, stories, notes, quotes, grids, inset maps and picture lists are reusable page layouts that you can pair freely.

The layout picker shows all layouts together: spread layouts span two slots, and page layouts take one, with four page slots across. The patterned blank tile represents an intentionally empty page. Every starter page layout works on either side. Picture list is one reusable layout with optional closing text; additional occurrences continue the list.

Click the left or right half of a spread to select that side. Choose a page layout in the layout picker to split a spread into independent pages. The other side keeps its remembered page or starts blank. The Inspector’s **Layout** section edits the selected page; **On this page** lists its content. Left/right arrows move between pages. The spread list, duplicate, delete and reorder continue to act on whole spreads.

- Choose another page layout to change only the selected page, or drag a layout onto either half to apply it there.
- Choose **Blank page** to leave one side of a spread blank while keeping its content stored.
- Choose a spread layout to merge the pages. When both pages have content for the same box, the selected side wins.
- Use **Book → Swap Pages** to exchange both complete page layouts and their content. It is disabled when a layout is restricted to its current side.
- **Set aside** and **Replaced** identify where content came from. **Place in…** moves it into a compatible shown box, including a box on the facing page; an occupied box swaps its content back. **Discard** removes the assignment. Photos and texts remain available, and Undo restores the change.

Single opening and closing pages accept layouts allowed on their side and remain single units. The blank-page choice is available where a spread has two pages.

## Photos

- **Import:** use **Assets → Import…**, the **Import…** button of the Assets strip, or drop JPEG, PNG, WebP, AVIF or HEIC files onto the strip or a photo box. HEIC photos, as iPhones take them, are linked or stored as they are, like any photo; macOS draws them, and an export prints them at full resolution. Photos in Apple Photos are better added from there (drag them in), which also brings along the edits made in Photos.
- **Place:** drag a photo from the strip onto a photo box. Drag an unselected placed photo onto another box to swap them.
- **Crop:** click a placed photo, then drag to reposition it. Pinch, Control-scroll or use the toolbar slider to zoom. With the photo selected, `+` and `-` zoom it and the arrow keys move it, in larger steps with Shift; ⌘+ and ⌘- still zoom the canvas. **Reset Crop** fits the photo to its frame again. Each gesture is one undoable edit.
- **Caption:** click a caption printed on the page to type it there (an empty one shows "Add caption" while **Show caption** is on), select a placed photo and choose **Caption…**, or right-click it and choose **Edit Caption…**. Typing on the page works in templates whose pages mark their captions, such as the starter. The caption belongs to the photo, wherever it is placed; whether a page prints it is a setting of the template.
- **Rotate or flip:** use **More photo actions** (the three dots) in the crop toolbar, or the box's context menu, for **Rotate Left**, **Rotate Right**, **Flip Horizontally** and **Flip Vertically**. With the photo selected, `[` and `]` rotate it; the menu shows both keys. The photo turns inside its box, in every layout of the spread; the crop keeps its centre and zoom.
- **Check resolution:** the crop toolbar compares print resolution with the template's minimum and target.
- **Replace or remove:** use **More photo actions** for **Replace Photo…**, **Remove Photo** and **Crop Values…**. With a photo selected, Backspace or Delete removes it from the box too; the photo stays in the book, and Undo brings it back with its crop. Empty boxes offer **Choose Photo…**. Both pick among the photos already in the book; to bring one in from disk, right-click the box and choose **Choose Photo File…**, or drop the file on it.

Escape, Return, **Done** or a click elsewhere deselects the photo. All four keep the crop: each gesture is already saved, so Escape has nothing to discard here. Only a caption being typed in **Caption…** is asked about, as below. Select a photo in the Assets strip to edit its title, caption, credit and alt text in the Inspector. To get there from a placed photo, right-click it on the page, or its row under **On this page** (or **On this spread**) in the Inspector, and choose **Show in Assets**; **Quick Look** is in the same menu. Texts offer both too.

### Photo sets

Some layouts take any number of photos instead of a fixed set of boxes, such as the starter's **Day by day**, which sorts them by when they were taken, one row per day. Such a layout holds a photo set:

- **Add:** drop photos anywhere on the set: on one of its photos, or on the area marked **Drop photos**. Each photo you drop is added; none is replaced. Dropping several at once adds them all. To swap one photo for another, use **Replace Photo…**.
- **Remove:** select a photo and press Backspace or Delete, or choose **Remove Photo**. The photo leaves the set, and the others close up; it stays in the book, and Undo brings it back.
- **Reorder:** drag a photo onto another photo of the same set to swap their places. Each keeps its crop. A layout may arrange the photos by an order of its own, as Day by day does by capture time; the order you set then decides only between photos without one.
- **Move out:** drag a photo of the set onto an empty photo box to move it there, or onto a filled one to swap the two photos. Drag a photo from a box onto the set to add it to the set.
- **Inspector:** the set is one row, with its name and how many photos it holds, such as *Photos · 12*. Click it to list the photos; click one to edit it, as on the page.
- **Limit:** a layout may show at most so many photos of a set. A drop that does not fit adds what fits and says the set is full. When a spread switches to a layout that shows fewer, the others are kept, not shown: the Book check warns with *More photos than the set shows*, and the Inspector lists them as **Not shown** with a **Remove** button. Switching back to the larger layout shows them all again.
- **Switching layouts:** layouts that offer the same set share its photos, such as Day by day on a spread and **Days** on one page. A layout without the set lists it under **Set aside** as one entry, and returns it when you switch back.

## Text

Drop a Markdown file onto a text box, or click the box to assign or import a text. Assign the same text to several boxes to continue its text through the book.

Drag a text box that holds a text onto another text box to swap the two texts, or onto an empty text box to move it there. Only the dragged box's assignment moves: other boxes the text continues through keep it. Undo reverts the swap in one step.

**New Text** in the strip's **Texts** tab creates a text inside the book, saved as a Markdown file. A text's pencil button (**Edit Text…**) or **Edit Text…** in a placed text box's context menu opens ImageFlow's text editor with a live preview. Use **Edit → Find → Find…** (⌘F), **Find Next** (⌘G) and **Find Previous** (⇧⌘G) to search within the text. Changes save after a short pause. Linked texts offer a choice to edit the original or copy it into the book first.

External changes reload automatically unless you have pending edits; then the editor asks you to resolve the conflict. Changes made to a text or template file outside ImageFlow, by you or an agent, are not steps of the book's Undo: Undo only goes back through the book's own edits. Keep a copy of the files before a larger outside pass.

## Settings and on-page editing

Book settings are in the sidebar. Spread or page, box and element settings are in the Inspector. Click an item on the page, or select it under **On this spread** / **On this page**, to open its controls. Templates can provide a popover, an on-page editor (such as the Photobook map) or direct text editing.

When the two pages of a spread have a layout each and both have the same setting, a line under the setting says where the other page differs. Right-click the setting and choose **Apply to Both Pages** to give both the value you see; Undo takes it back in one step.

Typed settings apply on Enter or when you leave the field. Escape closes the controls; when you typed something that is not applied yet, it first asks whether to **Keep Editing** or **Discard Changes**, in a popover, in a photo’s caption and in text typed on the page alike. Choices apply immediately. Changes can be undone.
