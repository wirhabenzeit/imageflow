# Print format

`format` is a single `PrintFormat` as sketched in `spikes/pdf-format/print-format-sketch.md` (PR #2): trim, bleed per edge, safe insets, structure (`delivery: 'pages' | 'spreads'`, `ends: 'single-pages' | 'inside-covers'`, page-count rule), and output constraints (container, colour space, transparency policy, resolution range, raster size, font rules, minimum text size). The platform resolves it into concrete geometry once.

A template declares either one `format` or several named `formats`, which the user chooses between under **the template’s settings → Format**:

```tsx
formats: {
  square: bookFormat('Square · 29 × 29 cm', 290, 290),
  landscape: bookFormat('Landscape · 32 × 24 cm', 320, 240),
},
defaultFormat: 'square',   // optional; otherwise the first format
```

`printFormat({ label, trim, bleed, safe, pageCount, delivery?, ends?, output? })` builds a complete `PrintFormat` with less repetition. `bleed` and `safe` take one length for all four sides (`mm(12)`), `{ all, …sides }` where named sides override `all` (`{ all: mm(3), binding: mm(0) }`), or all four sides. `delivery` defaults to `'pages'`, `ends` to `'single-pages'` (to `'inside-covers'` when `delivery` is `'spreads'`, since a PDF of whole spreads cannot open on a single page), and `output` to `{ container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' }`, with given fields replacing those. The result is an ordinary `PrintFormat`. `get_authoring_context` reports every preset in full under `template.printFormats` (by format ID, `default` for a single `format`), next to the active `template.format`, its `formatId` and the `formats` labels. It describes geometry, not a printer's product: page counts, resolution, minimum text size, font rules and file-size limits come from the printer's specification.

`output` says what the printer's PDF must be. Only `container`, `colorSpace` and `transparency` are required, and `printFormat` fills those in; a check whose field is left out does not run.

| Field | Value | What it does |
| --- | --- | --- |
| `container` | `'pdf'` | The file format. PDF is the only one. |
| `colorSpace` | `'sRGB'` | The colour space of the PDF. sRGB is the only one. |
| `transparency` | `'allow'` or `'forbid'` | With `'forbid'`, export reports every page whose PDF uses transparency. |
| `resolution` | `{ min, target, max }` in ppi, with `min` ≤ `target` ≤ `max` | A placed photo below `min` at its printed size is an error (`photo-resolution-low`), and the crop toolbar marks it low, or fair below `target`. `<RenderedImage>` pictures are drawn at `target` for export (300 when left out). Export loads photos no larger than `max` needs (300 when left out). |
| `minTextSize` | A length, such as `pt(7)` | The Book check warns about smaller text (`text-too-small`), except in nodes marked `decorative`. |
| `maxFileSize` | bytes | Export reports a larger PDF (`pdf-file-size`). A format's limit is for the content PDF, a cover format's for the cover PDF. |

A cover format's `output` has the same fields. Photos on the cover are checked and loaded by the cover's `resolution`.

Each entry is a complete `PrintFormat`, so presets may differ in bleed, safe area, page-count rules and output limits, not only in trim. Every format is validated when the template loads (schema and geometry: PDF edges between 10 and 1000 mm, binding bleed within the facing page, safe insets leaving room inside the trim), so a broken preset is a template error rather than something a book discovers after switching to it. The choice is stored as `format` in `project.json` and applies to the whole book. A project without it uses `defaultFormat`, else the first format. A project naming a format the template no longer has is previewed in the default format, but the Book check reports an error, so export asks for confirmation until a format is chosen again. A template with a single `format` ignores the project's choice.

Changing the format re-renders the book: assignments, crops and text sources stay, while text flow, photo resolution and print checks are recomputed. Layouts adapt through `ctx.format` (resolved millimetres), `ctx.geometry` (the geometry helpers for that format), `ctx.formatId` (the chosen key, or `'default'` for a single `format`), and the `--trim-*`, `--bleed-*` and `--safe-*` CSS variables of `<Spread>`. The starter template draws its layouts on a 290 × 290 design page and scales positions with the trim size; full-bleed boxes use the bleed variables directly.

Arbitrary dimensions within declared limits, rather than named presets, are not supported yet.

## Exterior covers

Declare `coverFormats` keyed by interior format ID, and `coverLayouts`. Covers are included in the contract-1 baseline as `physical-covers`; no `requires` entry is needed. For a template with a single `format`, use the key `default`. A cover layout is available for every declared cover format unless its `formats` list names specific IDs. An interior format without a corresponding cover specification opens in the usual content editor.

Each cover layout renders one full exterior sheet. It can declare photo boxes, Markdown boxes ([Texts on the cover](#texts-on-the-cover)), parameters, and elements with generated controls. The render context provides `cover.sheet`, `cover.trim`, and `cover.regions` for the back, spine, front and optional flaps, in millimetres. Use `cover.safe` for text placement. A region can have a `null` safe area if its insets consume the available space. `cover.sheet` starts at negative trim-relative coordinates so artwork can extend into the wrap or bleed.

Otherwise a cover layout reads what a spread layout reads (`CoverRenderContext`): `params`, `document`, `boxes` and `elements`, `edit`, `Text`, `Caption`, `PhotoBox`, `MarkdownBox` and `Element`, `mode` and `view`, and `book`, the whole book as every spread sees it. A cover can name the book's page count on the spine (`ctx.book.pageCount`, or `ctx.interiorPageCount` for the count its spine is sized for), show the first photo of the book (`ctx.book.spreads`), or read an anchor's page. `format` is the interior format the cover wraps, so the cover can match the pages' type sizes. Only what places a spread among the pages is missing: `pageNumbers`, `side` and `spread`, and `geometry` has only `inset`, `grid` and `css`, since the cover's own sheet is `cover`.

The editor shows the cover as the book's first sheet, above the first spread, in the canvas and the thumbnails. It is selected and edited as a spread is: its boxes and elements are clicked to edit, `presentation="inline"` text is typed on the cover, photos are cropped and dropped on it, Markdown files are dropped on its Markdown boxes, an element with an `editor` opens it over the cover, a node marked with document parameters a document editor owns opens that editor, and the Inspector's layout picker previews the cover in each of its layouts. Element editors opened from the cover get the cover's context: `context.pageNumbers` is empty and `context.spread` is `'.cover'`. Export exports the selected sheet's PDF, and the menu beside it the other one. Switching a cover's layout keeps its content by box, element and parameter ID. The Book check runs the spreads' checks on it too: undeclared or missing boxes, template `issue()` findings, photo resolution, sources, fonts, text size and safe areas (fold avoidance counts as outside them), and text that overflows or overlaps.

### Texts on the cover

A dust jacket's flap text, a blurb on the back or a colophon on the back flap belong to the book's content: authors write them where they write the rest of the book. Declare them as Markdown boxes of the cover layout and draw them with `ctx.MarkdownBox`, as on a page. Included in the contract-1 baseline as `cover-text`; no `requires` entry is needed.

```tsx
coverLayouts: {
  jacket: {
    label: 'Jacket',
    boxes: {
      hero: box.photo('Wrap photo'),
      frontFlap: box.markdown('Front flap text', { composition: 'flap' }),
    },
    render: (ctx) => {
      const flap = ctx.cover.safe.frontFlap;
      return <>
        <ctx.PhotoBox id="hero" rect={ctx.cover.sheet} />
        {flap && <ctx.MarkdownBox id="frontFlap" rect={flap} className="flap-text" />}
      </>;
    },
  },
},
```

- **It starts and ends there.** A cover text never continues on a page, and no text continues onto the cover, so a cover box has no `flowOrder`. Text that does not fit is a `text-overflow` error on the cover, which asks to shorten the text or enlarge the box.
- **Assigned as on a page.** The user drops a file from the Texts tab or Finder on the box, linked or copied, and uses Replace and Remove in the Inspector; agents use `assign_source` and `clear_box` with `cover: true`. The text keeps its dialect, and an edit to a linked file shows on the cover.
- **Rendered as on a page.** `composition` names one of the template's [`compositions`](boxes-and-elements.md#composing-a-text), which receive `document`, so a two-language edition picks its section on the cover with the same code as inside the book. The header's fields (`ctx.boxes.frontFlap.text.meta`), `lang` and hyphenation work as in a page's box; `text.part` and `text.partCount` are both 1.
- **The same text inside the book too.** A text may be on the cover and on a page: each shows it from the start, and the flow inside the book is unchanged. [`ctx.book.texts`](anchors-and-index.md#texts) lists the cover box with `cover: true` after the boxes inside the book.
- **Formats without flaps.** Every declared box must be drawn, on the cover as on a spread. Give a jacket's flap texts a layout of their own, limited with `formats` to the cover formats with flaps; switching to a layout without the box keeps its text with the cover, as switching a spread's layout does.

Print specifications can use fixed widths or inclusive page-count bands for the spine and both flaps. Bands cover every valid interior page count, with printer rounding applied in the source unit. Interior page counts include blank pages. Guides and provisional sizing appear in the editor and preview metadata.

### Printer presets

The Photobook starter has measured presets in `print-presets.ts`: `whiteWallGallerySquare({ paper })` for WhiteWall Gallery Square (Fuji Crystal Archive, Fedrigoni gloss and Sappi silk-matt papers) and `blurbLargeSquare({ paper, cover })` for Blurb Large Square (six papers, `'imageWrap'` or `'dustJacket'`). Each returns `{ format, coverFormat, researched, sources }`. The interior format and the cover come together because the cover's panels, height and spine bands depend on the interior trim and page-count rule. To use a preset, copy `print-presets.ts` into your template folder. It is part of the template, so a book keeps the values it was made with when the app updates.

```tsx
import { blurbLargeSquare, whiteWallGallerySquare } from './print-presets';

const whiteWall = whiteWallGallerySquare({ paper: 'fujiCrystalArchive' });
const blurb = blurbLargeSquare({ paper: 'premiumMatte', cover: 'dustJacket' });

export default defineTemplate({
  // …
  formats: {
    whiteWall: { ...whiteWall.format, label: 'WhiteWall · 29 × 29 cm' },
    blurb: blurb.format,
  },
  coverFormats: { whiteWall: whiteWall.coverFormat, blurb: blurb.coverFormat },
  coverLayouts: { /* … */ },
});
```

A preset is plain data. Spread it to change a field, for example `{ ...blurb.coverFormat, foldAvoidance: { back: pt(18), front: pt(18) } }`. The values were measured from the printers' calculators, templates and help pages on the `researched` date. They were not tested with the printers' uploaders, so check them against `sources` before ordering. If a printer changes its specification, add the new values beside the old ones instead of editing them, so existing books keep their size.

### A custom cover

For any other printer, write the `CoverFormat` yourself, from the printer's cover template or calculator. This one is for a 21 × 21 cm hardcover with a 5 mm spine up to 40 pages and 7 mm up to 80, with 15 mm wrapped around the board on each edge:

```tsx
const edges = (length: Length) => ({ top: length, right: length, bottom: length, left: length });

formats: {
  square: printFormat({ label: 'Square · 21 × 21 cm', trim: { width: mm(210), height: mm(210) },
    bleed: { all: mm(3), binding: mm(0) }, safe: mm(5), pageCount: { min: 24, max: 80, step: 2 } }),
},
coverFormats: {
  square: {
    kind: 'wrap',
    height: mm(216), panels: { back: mm(213), front: mm(213) },   // the cover board, front and back
    widths: { kind: 'page-bands', bands: [
      { from: 24, to: 40, value: { spine: mm(5) } },
      { from: 42, to: 80, value: { spine: mm(7) } },
    ] },
    outer: { kind: 'wrap', insets: edges(mm(15)) },                // 'bleed' for a jacket or a softcover
    safe: { back: edges(mm(8)), front: edges(mm(8)), spine: edges(mm(1)) },
    foldAvoidance: { back: mm(8), front: mm(8) },                  // a warning band next to the spine
    output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' },
  },
},
```

The bands must cover every page count the interior allows, here 24 to 80 in steps of two. A dust jacket adds `flaps: { back, front }` to each band's `value` and declares `flaps: { safe: { back, front } }` on the cover. Use `widths: { kind: 'fixed', value: { spine } }` when the spine does not depend on the page count.

## Formats without facing pages

Wall calendars, cards, loose print series and posters have no facing pages. Declare them with `facingPages: false`, and every unit of the book is one page: the editor, the thumbnails, the Book check and export works page by page instead of spread by spread. The name follows print convention (InDesign's *Facing Pages* setting).

```tsx
format: printFormat({
  label: 'Wall calendar · A4 portrait',
  trim: { width: mm(210), height: mm(297) },
  facingPages: false,
  bleed: mm(3),                                   // or { all: mm(3), left: mm(5) }
  safe: { top: mm(8), bottom: mm(8), left: mm(8), right: mm(8) },
  pageCount: { min: 13, max: 13, step: 1 },
}),
```

In `PrintFormat` the flag is `structure.facingPages`, and the format's schema depends on it:

| | `facingPages: true` (default) | `facingPages: false` |
|---|---|---|
| `bleed`, `safe` sides | `top`, `bottom`, `outside`, `binding` | `top`, `bottom`, `left`, `right` |
| `delivery` | `'pages'` or `'spreads'` | not allowed: always one page per PDF page |
| `ends` | `'single-pages'` or `'inside-covers'` | not allowed |
| `pageCount.step` | `2` or `4` | `1`, `2` or `4` |

The `all` shorthand of `bleed` and `safe` works in both. A side name of the other kind is a schema error with a hint. Geometry is validated the same way: without facing pages, the PDF page is the trim plus the left and right bleed wide, and the safe insets must leave space inside the trim.

Layouts for these formats use `span: 'page'` (see [Spread spans](#spread-spans)). In a format without facing pages, `ctx.format` and `ctx.geometry` describe one page: `ctx.format.facingPages` is `false`, `bleed` and `safe` have `left` and `right`, `spreadWidth` is the page width, `ctx.geometry.page(area?)` takes no side and `ctx.geometry.spread()` throws. `ctx.pageNumbers` is `{ number }`, anchors report `side: 'page'`, and `ctx.book.pageCount` counts pages as usual. `<Spread>` sets `--bleed-left`, `--bleed-right`, `--safe-left` and `--safe-right` instead of the outside and binding variables. The export has one PDF page per unit, with bleed on all four sides and a TrimBox inset by the bleed on each edge.

The Wall calendar starter, `sample/calendar/template/index.tsx`, is a complete example: two landscape formats without facing pages, a cover and a month layout, months numbered by `month` anchors (`ctx.book.anchors('month')`), and type sizes scaled with the trim width.

## Spread spans

`span` says which pages a layout occupies, and so which formats it fits:

| `span` | Fits | Pages |
|---|---|---|
| `'spread'` | formats with facing pages | two facing pages |
| `'page'` | any format, subject to `sides` | one page; one half of a facing sheet, a single book end, or a non-facing unit |

`span` defaults to `'page'` when no format of the template has facing pages, and to `'spread'` otherwise, so a calendar template does not repeat it on every layout. A layout whose `span` fits none of the template's formats loads with a `declaration-span-unused` warning.

Page designs use `page()` and `<Page>` with page-local coordinates, with optional `sides` restrictions. See [Page layouts](page-layouts.md). `span: 'left'` and `span: 'right'`, the end-page layouts of the betas drawn in spread coordinates, were removed before 1.0.0: a template that declares one fails to load, with an error that names `page()` and `sides` ([removed features](compatibility.md#persistence-and-evolution)).

## Book ends

The template and the format each have one job. The template offers layouts with a `span`: a page layout allowing the right side for the opening, a page layout allowing the left side for the closing, and spread layouts or two composed page layouts in between. The format states what the printer expects, and export follows the format alone. `ends` is therefore a requirement, not a permission:

| `ends` | First spread | Last spread | In between |
|---|---|---|---|
| `'single-pages'` (e.g. Blurb) | a page layout allowing right | a page layout allowing left | full sheets: one spread layout or two page layouts |
| `'inside-covers'` (e.g. Saal) | full spread; left half printed on the inside cover | full spread; right half printed on the inside cover | full spreads |

- **Page sequence.** A book that breaks the rule gets a `page-sequence` finding naming the first or last spread, with the kind of layout to switch it to. While the book is edited, checked or saved (in the app and with MCP), it is a warning: a growing book often breaks the rule for a while, and nothing refuses a save because of it. PDF export and the proof report it as an error; PDF export asks for confirmation before saving. A book of only its opening page is reported as missing its closing page. The cover follows the interior: while it is edited and checked, an interior that does not fit yet is a warning on the cover (`cover-page-count`, `cover-page-sequence`), and cover export is blocked until it fits.
- **`delivery` and `ends`.** Single end pages need page delivery: `delivery: 'spreads'` with `ends: 'single-pages'` is a schema error, because a PDF of whole spreads cannot open on a single right page. `printFormat` defaults `ends` to `'inside-covers'` when `delivery` is `'spreads'`, else to `'single-pages'`. A page layout is a whole unit only at a single book end; in a format with `ends: 'inside-covers'` it is used on one side of a sheet shown as pages.
- **Editor.** With `'single-pages'`, nothing is inserted before the opening page or after the closing page, spreads do not move into or out of the end positions, and the end pages are not duplicated. The layout picker at the first and last positions offers page layouts allowed on that side. An empty book starts with a layout allowed on the right. Removing an end spread stays possible and is reported by the page sequence. MCP supports page-addressed edits and `insert_page_pair` (see [Page layouts](page-layouts.md)); whole-sheet commands `insert_spread`, `duplicate_spread` and `move_spread` follow the same rules and fail with `INVALID_POSITION`; `switch_layout` fails with `INCOMPATIBLE_LAYOUT` naming the kind of layout the position requires.
- **Declaration check.** A template with a `'single-pages'` format but no page layout allowed on the right or no page layout allowed on the left loads with a `declaration-ends-missing` warning.
- **Opening spreads** may be only the start of a book, so full spreads may come first or last among them; single pages must still be at their own end.

A template may offer formats of both kinds side by side. The layout picker, new spreads and fixtures use only the layouts that fit the chosen format. A format change never restructures saved sheets. A split sheet in a format without facing pages remains split and reports a `layout-format-mismatch` error; choose a page layout to merge it into one unit, or switch back. A book that switches to a format its layouts do not fit still previews (a page layout is drawn on a spread, a spread layout on one page), but the Book check, `check_book` and export report a `layout-format-mismatch` error ("Layouts don’t fit the format") naming each such spread or page, until its layouts are switched. Unlike a page count or book ends that a growing book has not reached yet, a layout of the wrong kind or side is an error everywhere, also on the cover; a page layout that allows only the other side at a book end is one too. The picker of a mismatched spread offers the layouts that fit the new format. Switching back to the earlier format restores the book; assignments, crops and text sources are kept, as with any format change. Opening spreads are checked against the formats of the default format's kind, because a new book starts in the default format.
