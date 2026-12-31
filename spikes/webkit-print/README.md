# What `WKWebView.pdf` makes of CSS effects

**A gradient with transparency comes out solid black**: linear, radial, as a mask, and as an SVG gradient. Flat transparency, opacity, `multiply`, shadows, blur, rounded clips, `background-clip: text` and PNGs with transparency are right. macOS 27.3.

`remedies.html` tries ways around it for a CSS gradient. A filter that really computes something (`brightness(.9999)`, `contrast(1.0001)`, `blur(.01px)`) makes the element a picture with a mask, at 144 ppi here, which prints right. Filters that do nothing, `opacity`, blending and layers do not help.

```sh
mkdir -p out && swiftc -swift-version 5 effects.swift -o out/effects
out/effects effects && out/effects remedies    # out/PAGE.pdf, out/PAGE-screen.png
```

## Whole books

`bench cef|webkit BOOK print FOLDER [pdf|parallel|undecoded]` (`spikes/ipad-webkit/engines`, [removed since](../ipad-webkit/README.md)) prints a book with the app's own export (`SwiftPages.printed`, `PrintedBook.finish`), over either engine, and says what the time is made of. WebKit makes each page with `WKWebView.pdf(configuration:)`. Three sample books, medians of three runs, M4 Pro:

| | `starter`, 32 pages: Chromium | WebKit | `calendar`, 13 pages: Chromium | WebKit | `typography`, 14 pages: Chromium | WebKit |
| --- | --- | --- | --- | --- | --- | --- |
| The book laid out | 3.0 s | 3.0 s | 0.9 s | 1.5 s | 0.5 s | 0.6 s |
| The bench decodes every photo | | 3.3 s | | 3.2 s | | 0 |
| The pages made | 0.16 s | 3.7 s | 0.06 s | 6.1 s | 0.08 s | 0.4 s |
| The pages drawn again into one file | | 4.0 s | | 3.8 s | | 0.5 s |
| **All** | **3.2 s** | **14.0 s** | **0.9 s** | **14.6 s** | **0.6 s** | **1.6 s** |
| The file | 121 MB | 145 MB | 42 MB | 83 MB | 11 MB | 24 MB |

- **The book is laid out as fast in both.** All of the difference is in writing the PDF: Chromium writes 121 MB in 0.16 s.
- **Decoding the photos first is the bench's doing**, against a photo that is printed only as far as it has been read. All at once (`parallel`) it takes 0.9 s in place of 3.3 s. Without it (`undecoded`) `starter` takes 9.7 s and `calendar` 11.6 s, and no page lacked a photo in the runs that were compared with Chromium's page by page. Whether it can be left out was not shown: see the last point.
- **Drawing the pages again** is how the bench makes one file of them at the paper's size. Binding them with PDFKit takes as long, when the file is written (4.1 to 4.5 s). A program that copies the pages' objects takes a fortieth of that: see [below](#what-closes-the-difference).
- **The file is larger by one or two photos**, which WebKit stores without loss: a photo of 6000 × 4000 pixels is then 45 MB in place of 5.6 MB. All the others are the same JPEG bytes as Chromium's. It is nearly always the first photo of the book (`calendar`, `typography`, and `starter` when its photos are decoded first). Without the decoding `starter` was 121 MB in six runs of nine, 145 MB in two and 179 MB in one. Why that photo is not known: it is drawn as the others are; it is so too when the pages lie far below what the view shows; and a first PDF that is thrown away changes nothing. Whether it stays at one or two in a book of hundreds of photos was not tried.
- Pages, page sizes and the findings of the app's PDF check are the same. Fonts are embedded, none as Type 3.
- The transparent gradient over the title photo of `starter` hid its lower half, and the PDF check found nothing wrong. The bench mends CSS gradients and masks, not SVG; an element that also holds text would have its text turned into a picture.
- `createPDF` rounds a page's rectangle to whole points. The bench lays the pages out at whole pixels, one apart from another.
- The space above a heading over all columns is lost (3 pages of `starter`), as on the screen.
- Text copied out of the PDF loses ligatures (ft, fj, fi). The Mac's print operation gave a wrong number of pages.
- Printed right after opening, a book can lack photos that have not been read yet, in either engine and without an error. The bench waits; `early` does not.

Not tried: maps and other `RenderedImage`s, a cover with contents, crop marks, the proof, real books, and a print shop.

### What closes the difference

Tried in the bench with `GAP=…` in the environment, on an Apple M6 with 16 GB (not the Mac above). Medians of three runs: all of it, and in brackets the book laid out and the PDF written.

| | `starter`, 32 pages | `calendar`, 13 pages | `typography`, 14 pages |
| --- | --- | --- | --- |
| Chromium | 3.2 s (3.0 + 0.17) | 0.85 s (0.78 + 0.06) | 0.60 s (0.52 + 0.07) |
| WebKit as above (`pdf`) | 13.9 s (3.0 + 10.9) | 14.1 s (1.2 + 12.8) | 1.5 s (0.58 + 0.92) |
| `undecoded` with `GAP=sync,merge` | 6.1 s (2.6 + 3.4) | 4.7 s (0.32 + 4.4) | 0.70 s (0.51 + 0.18) |
| … and with `GAP=sync,merge,small,far` | 4.0 s (2.7 + 1.25) | 0.56 s (0.38 + 0.17) | not run |
| The file with `sync,merge` (Chromium's) | 121.2 MB (120.9) | 42.2 MB (42.1) | 11.0 MB (11.4) |

- **`sync`: no photo is stored without loss, and none has to be decoded first.** CoreGraphics keeps a photo's JPEG bytes only for an image that came whole from its file. A frame that WebKit decoded beside the main thread is of another kind, and the PDF takes it when
  it finds one: `decode()` always makes such a frame, and so can a paint for the screen. With `decoding="sync"` on every `img`, and `decode()` only waiting for the photo to be read, all photos were JPEG in three runs of each book. That is the 45 MB photo
  above, and the 3.3 s of decoding.
- **`merge`: the pages are joined by their objects** ([`join.swift`](../ipad-webkit/engines/Sources/join.swift), 230 lines, no library): 0.06 to 0.1 s for 32 pages in place of 3.5 to 4 s of drawing them again. It reads what CoreGraphics writes (a plain table of
  objects, one content stream a page), puts each page into a form that is scaled to the paper, and shares what two pages have alike, so a photo on two pages is in the file once.
- **What is left is CoreGraphics decoding each JPEG** in the web process, without the GPU, although it then stores the JPEG's own bytes: about 0.34 s for a photo of 24 megapixels.
- **`small`: the page gets a photo at a half to an eighth of its size**, no smaller than 1500 pixels, and the join puts the photo itself in its place, found by the bytes of the small one. Without `far` one to three photos of a book were stored without
  loss, at the small size: they would print coarse. `far` paints nothing for the screen before the PDF (the pages lie 60 000 pixels down, the document is hidden until then), and then every photo was put back in three runs of each book. Why it helps is
  not known. An export built on this has to count that every small photo was found, and make a page again with the photos themselves when one was not.
- **Checked:** pages and page sizes as Chromium's (`pdfinfo`); every photo a JPEG, with as many pixels as in Chromium's file for `calendar` and 463 against 457 megapixels for `starter` (`pdfimages -list`); the pages as pictures at 30 dpi equal to those of the file that is drawn again, pixel for pixel, and with
  `small` within 0.03% of the pixels on the worst page; the app's PDF check as before.
- Not tried: several web views at once, one `createPDF` for all pages (it cuts a rectangle taller than 14 400 points), a PNG of 1 × 256 pixels as a cheaper remedy for the gradient, real books, an iPad.

```sh
open -n -W --env GAP=sync,merge,small,far --stdout OUT.json out/Bench.app --args webkit starter print FOLDER undecoded    # in ../ipad-webkit/engines, as it was
```
