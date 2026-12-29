# What `WKWebView.pdf` makes of CSS effects

**A gradient with transparency comes out solid black**: linear, radial, as a mask, and as an SVG gradient. Flat transparency, opacity, `multiply`, shadows, blur, rounded clips, `background-clip: text` and PNGs with transparency are right. macOS 27.3.

`remedies.html` tries ways around it for a CSS gradient. A filter that really computes something (`brightness(.9999)`, `contrast(1.0001)`, `blur(.01px)`) makes the element a picture with a mask, at 144 ppi here, which prints right. Filters that do nothing, `opacity`, blending and layers do not help.

```sh
mkdir -p out && swiftc -swift-version 5 effects.swift -o out/effects
out/effects effects && out/effects remedies    # out/PAGE.pdf, out/PAGE-screen.png
```

## Whole books

`bench cef|webkit BOOK print FOLDER` ([`spikes/ipad-webkit/engines`](../ipad-webkit/engines)) prints a book with the app's own export (`SwiftPages.printed`, `PrintedBook.finish`), over either engine. WebKit makes each page with `WKWebView.pdf(configuration:)`. Three sample books, one run each, M4 Pro:

| | Chromium | WebKit |
| --- | --- | --- |
| `starter`, 32 pages | 3.7 s, 121 MB | 17.2 s, 145 MB |
| `calendar`, 13 pages | 1.0 s, 42 MB | 18.0 s, 83 MB |
| `typography`, 14 pages | 0.7 s, 11 MB | 1.9 s, 24 MB |

- Pages, page sizes and the findings of the app's PDF check are the same. Fonts are embedded, none as Type 3. Most photos are the same JPEG bytes; a few are stored without loss, which makes the file larger.
- The transparent gradient over the title photo of `starter` hid its lower half, and the PDF check found nothing wrong. The bench mends CSS gradients and masks, not SVG; an element that also holds text would have its text turned into a picture.
- `createPDF` rounds a page's rectangle to whole points. The bench lays the pages out at whole pixels, one apart from another.
- The space above a heading over all columns is lost (3 pages of `starter`), as on the screen.
- WebKit itself takes 4.6 of the 17 s for `starter` and 7.1 of the 17.5 s for `calendar`. The rest is not measured by itself.
- Text copied out of the PDF loses ligatures (ft, fj, fi). The Mac's print operation gave a wrong number of pages.
- Printed right after opening, a book can lack photos that have not been read yet, in either engine and without an error. The bench waits; `early` does not.

Not tried: maps and other `RenderedImage`s, a cover with contents, crop marks, the proof, real books, and a print shop.
