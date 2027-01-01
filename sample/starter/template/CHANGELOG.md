# Photobook starter: changes

What changed in each version of the built-in starter (`imageflow-starter`), so a book whose template was copied from
an earlier version can bring over what it wants. A book's template is its own copy: updating ImageFlow never changes
it. Compare the two with the `read_library_template` agent tool, port the parts you want by hand, and then raise
`basedOn.version` in your template.

## 0.16.1

- **Maps with contour lines** (the Lines style) wait up to 45 s for an elevation tile instead of 10 s (`timeoutMs` in
  `map-styles.ts`), and a map that timed out says so (`TimeoutError`, in `map.tsx`), so ImageFlow draws it once more.

## 0.16.0

- **Level with facing page** (`ctx.facing()` and `ctx.geometry.mirror()`): **Framed photo** (`photoFramed`) and
  **Notes** (`notePage`) add an **Alignment** setting (`Own` or `Level with facing page`) that lines their framed edges
  up with the boxes or elements on the opposite page and mirrors a single framed box across the fold.
- **Story spread** (`storySpread`): a new spread layout that flows one Markdown box across both pages (`rects`) and
  keeps the right page's columns level below an opening section heading (`alignHeads`), sharing the `body` box with
  **Story** (`textPage`).
- **Text composition** (`compositions.story`): story Markdown boxes compose `##` section headings with `data-keep-next`
  and `column-span: all`, and print an optional YAML `date:` header at the start of the text.
- **Dust jacket cover with Markdown boxes** (`coverLayouts.jacket`, `formats: ['blurbJacket']`): back cover and flap
  texts are cover Markdown boxes (`box.markdown` / `<MarkdownBox>`). Both cover layouts follow the book's light/dark
  theme and heading typeface, and **Photo wrap** uses `paragraphs` on its multiline cover texts.
- **Multi-paragraph notes & editable story titles**: **Notes** uses `paragraphs` on `ctx.Text`; **Story** uses
  `fallback` and `fallbackLabel` on its heading so an inherited YAML title can be clicked to override; **Chapter
  opener**, **Story**, **Story spread**, **Notes**, **Day by day** and **Days** declare `title(ctx)` so the spread list
  names each page after its heading.

## 0.15.0

- New layouts **Day by day** (a spread) and **Days** (a page), the worked example of a photo set (`box.photoSet`): any
  number of photos, sorted by when they were taken and set one row per day, with the day beside each row and the time
  under each photo. Both declare the set `days`, so switching between them keeps the photos; the page shows the first
  36 and the spread the first 60. Dropping photos anywhere on the set adds them. To bring them into a template copied
  from an earlier starter, copy `dayTitle`, `dayPhotos`, `dayGrid`, `photoDays`, `dayLabel`, `dayLayout` and `DayRows`
  with the two layouts from `index.tsx`, and the Day by day rules from `styles.css`. They need ImageFlow with photo sets
  (book format 7).
- The template declares `language: 'en'`, the language pages were already rendered in; the Day by day layouts write
  their dates in it. Change it, and the dates follow.

## 0.14.2

- A format's `output.maxFileSize` is one number of bytes, the limit of its content PDF, as a cover format's always
  was. In a template copied from an earlier starter, change `maxFileSize: { pages: 500_000_000 }` to
  `maxFileSize: 500_000_000` (twice in `index.tsx`); a template with the old form no longer loads, and says so.

## 0.14.1

- `vendor/LICENSES/` also holds the licence texts of the packages that the published bundles of MapLibre GL JS and
  maplibre-contour contain (17 files, such as `pbf.txt` and `@mapbox__vector-tile.txt`), so a book or an exported
  template carries them. No code changed. A template copied from an earlier starter can copy these files over; a
  dependency rebuild writes only the licence files of the packages the template imports itself, so copy them again
  after one.

## 0.14.0

- Uses the template API's names as they are fixed for ImageFlow 1.0.0; a template with the old names no longer loads
  or type-checks. In a template copied from an earlier starter, rename:
  - in the formats' `output`: `resolution: { minimum, target, maximum }` to `{ min, target, max }`, `minimumTextSize`
    to `minTextSize` and `maximumFileSize` to `maxFileSize` (`index.tsx` and `print-presets.ts`);
  - `ctx.page` to `ctx.pageNumbers`, as `Paper` and `PagePaper` read it for the page numbers;
  - `page` of a spread in `ctx.book.spreads` to `pageNumbers`, and `page` of one of its `photos` to `side` (the
    picture list);
  - `page` of a box in `ctx.book.texts` to `side` (`map.tsx`, the places of the story beside an inset map).

## 0.13.6

- `requires: ['physical-covers']` is gone: covers are part of what `contract: 1` provides. A template that keeps the
  entry still loads.

## 0.13.5

- The cover title, back text and flap texts use `presentation="inline"`: in the Cover view they are typed on the cover,
  as the title page's heading is.

## 0.13.4

- Photo captions use `<ctx.Caption box="hero" />` instead of a helper of their own: clicking a caption on the page
  types it there, saved with the photo as **Edit Caption…** saves it. With **Show caption** on and no caption yet, the
  editor shows "Add caption" where it will print; thumbnails and export do not.

## 0.13.3

- **Show caption** declares `shows: 'caption'`: entering the first caption of a photo switches it on. Its description
  says where captions are edited.

## 0.13.2

- The **Show caption** setting's description says where captions are edited: right-click the photo, on the page or in
  the Inspector's list, and choose **Show in Assets**.

## 0.13.1

- Measured print presets in `print-presets.ts`: WhiteWall Gallery Square (three papers) and Blurb Large Square (six
  papers, ImageWrap or dust jacket). Each returns the interior format and its cover together, with the research date
  and sources. The starter's own formats are unchanged.
- The photo and photo grid families use the built-in `choice` picker instead of a component (`Photo style`, `Grid
  size`).
- Maps: a list of country names set at given points, for countries the base map labels outside a regional map; the
  base map's labels give way to them.
- Maps: line labels follow winding lines (`maplibre-svg:features-of`) and sit on their straightest stretch; the Lines
  style labels contour heights; point and line labels the map's edge would cut are left out.

## 0.13.0

- Exterior covers: `coverFormats` for the Square (WhiteWall) and Blurb Large Square dust jacket formats, and a
  **Photo wrap** cover layout with a cover photo, title, spine title, back cover text and flap texts.

## 0.12.0

- Story pages take the text's YAML `title` as their heading, running head and contents entry.
- The Inset map marks the places named in the story beside it.
- Maps: Mapterhorn's no-data replies count as sea level, and map errors name the site and status that failed.
