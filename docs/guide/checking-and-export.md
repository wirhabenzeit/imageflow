# Checking and exporting

## Book check

The Book check runs after each change. It reports missing content, text that does not fit, low-resolution photos and template findings. Click its status-bar icon or choose **Book → Check Book** (⇧⌘K) to see them.

The panel lists each problem once, with the photos and pages it concerns. What needs something done comes first. Open a row to read what it means and what to do. Click a photo or page to select its spread, with the box outlined, or go through all findings with **Previous** and **Next**. The panel stays open while you work in the book; close it with **×** or Escape.

On a Mac without the photos' originals, the book is shown from previews, and that is no error. A line at the end of the panel, which the icon does not count, says how many originals are on another Mac, in a Lightroom catalog that can't be reached, not downloaded yet, or still uploading from another Mac. They are only needed for printing. If the originals are on this Mac too, choose **Locate Folder…** and select their folder.

A linked file that needs your approval on this Mac, and a file that went missing on the Mac that had it, are still reported.

Review errors and warnings before ordering a printed book.

## Export PDF

When the selected format offers an exterior cover, choose **Cover** in the toolbar and select a layout in the Inspector. Use **Guides** to see the trim, safe areas, and folds. An unfinished content page count shows a provisional sheet. The Cover preview tells you the page count it uses. To place a cover photo, drag a photo from the strip onto its box in the preview, or choose one in the Inspector.

Use **Export Cover PDF…** in Cover and **Export Content PDF…** in Content to save the two printer files. Cover export requires a supported interior page count and a selected cover layout.

Choose **File → Export PDF…** (⌘E), or click **Export PDF…** in the toolbar. Export uses the book's print format, including trim size and bleed, and reduces photos to its maximum resolution. It checks page count, photo resolution, missing content, unplaced text, PDF fonts, transparency restrictions and file-size limits.

If there are errors, export lists them and offers **Cancel** or **Export Anyway**. Exporting anyway saves the PDF with those problems; pages with unavailable originals, also those on another Mac, are marked and may use cached previews or placeholders. Warnings remain in Book check and do not require confirmation.

A rendering failure that prevents creating a usable PDF still stops export.

## Export a proof

To read the book through or send it to someone for comments, choose **File → Export Proof…** (⌥⌘E). Pick 1, 4 or 12 **Spreads per sheet** in the save panel. The proof keeps each spread together and prints it at trim size on A4 sheets. Each spread is labelled with its pages and layout, and with any Book check problems, such as an unavailable original.

A proof is much quicker than the print PDF. It shows the book as it is on screen, uses screen-sized photos, and skips the print checks. Don't send it to a printer: export the print PDF for that. The proof leaves out the cover.

## Print formats

Choose the format in the book settings in the left sidebar. The template defines trim size, bleed, safe area and output requirements.

Photobook offers WhiteWall Gallery Square, Blurb Large Square with a Premium Matte dust jacket, and a 320 × 240 mm landscape format. Wall calendar offers A3 and A2 landscape formats.

Upload a print PDF to your print service and order a proof before a full run. For template authors, see [Print format](../template-api/print-formats.md).
