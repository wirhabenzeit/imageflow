# Checking and exporting

## Book check

The Book check runs after each change. It reports missing content, text that does not fit, low-resolution photos and template findings. Click its status-bar icon or choose **Book → Check Book** (⇧⌘K) to see them. To inspect findings on one spread only, right-click that spread in the spread list or on the canvas and choose **Check This Spread** (shown whenever that spread has findings).

The panel lists each problem once, with the photos and pages it concerns. What needs something done comes first. Open a row to read what it means and what to do. Click a photo or page to select its spread, with the box outlined, or go through all findings with **Previous** and **Next**. The panel stays open while you work in the book; close it with **×** or Escape.

On a Mac without the photos' originals, the book is shown from previews, and that is no error. A line at the end of the panel, which the icon does not count, says how many originals are on another Mac, in a Lightroom catalog that can't be reached, not downloaded yet, or still uploading from another Mac. They are only needed for printing. If the originals are on this Mac too, choose **Locate Folder…** and select their folder.

A linked file that needs your approval on this Mac, and a file that went missing on the Mac that had it, are still reported.

Review errors and warnings before ordering a printed book.

## Export PDF

When the selected format offers an exterior cover, the cover is the book's first sheet, above the first spread in the canvas and the spread list. Click it to select it, and choose its layout in the Inspector. It is edited like a spread: click its text and boxes, crop its photo, or drag a photo from the strip onto its box. Use **View → Show Guides** to see the trim, safe areas, and folds. Until the content has a supported page count, the cover's label says which page count its draft size uses.

With the cover selected, the export button saves **Export Cover PDF…**; with a spread selected, **Export Content PDF…**. The menu beside it saves either one. Cover export requires a supported interior page count and a selected cover layout.

Choose **File → Export PDF…** (⌘E), or click **Export PDF…** in the toolbar. In a book with a cover, both read **Export Content PDF…** or **Export Cover PDF…**, as above. Export uses the book's print format, including trim size and bleed, and reduces photos to its maximum resolution. It checks page count, photo resolution, missing content, unplaced text, PDF fonts, transparency restrictions and file-size limits.

If there are errors, export lists them and offers **Cancel** or **Export Anyway**. Exporting anyway saves the PDF with those problems; pages with unavailable originals, also those on another Mac, are marked and may use cached previews or placeholders. Warnings remain in Book check and do not require confirmation.

A rendering failure that prevents creating a usable PDF still stops export.

## Export a proof

To read the book through or send it to someone for comments, choose **File → Export Proof…** (⌥⌘E). Pick 1, 4 or 12 **Spreads per sheet** in the save panel. The proof keeps each spread together and prints it at trim size on A4 sheets. Each spread is labelled with its pages and layout, and with any Book check problems, such as an unavailable original.

A book with a cover also offers **Include cover**, on by default. The proof then starts with the whole cover on an A4 sheet of its own: back, spine and front, plus any flaps, cut to the trim, with the folds marked as dashed lines. The proof remembers both choices for the next one.

A proof is much quicker than the print PDF. It shows the book as it is on screen, uses screen-sized photos, and skips the print checks. Don't send it to a printer: export the print PDF for that, and **Export Cover PDF…** for the cover.

## Print a proof

To have the proof on paper, choose **File → Print…** (⌘P), pick the spreads per sheet and whether to include the cover, and click **Print…**. The print dialog of macOS follows, with the printer, copies and paper. Pages are made smaller where a printer cannot print to the edge. For the finished book, export the print PDF and send it to your print service.

## Print formats

Choose the format in the book settings in the sidebar. The template defines trim size, bleed, safe area and output requirements.

Photobook offers WhiteWall Gallery Square, Blurb Large Square with a Premium Matte dust jacket, and a 320 × 240 mm landscape format. Wall calendar offers A3 and A2 landscape formats.

Upload a print PDF to your print service and order a proof before a full run. For template authors, see [Print format](../template-api/print-formats.md).
