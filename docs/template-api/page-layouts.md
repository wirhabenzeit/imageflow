# Page layouts

Included in the contract-1 baseline as `page-layouts`; no `requires` entry is needed.

A facing spread can show one spread layout or two independently chosen page layouts. Declare reusable pages with `page()` and render them inside `<Page>`. The same page design can be used on the left, the right, at a book end, or in a format without facing pages.

```tsx
import { box, defineTemplate, mm, p, Page, printFormat } from 'imageflow';

export default defineTemplate({
  id: 'page-book', version: '1', contract: 1,
  format: printFormat({
    label: 'Square', trim: { width: mm(200), height: mm(200) },
    bleed: mm(3), safe: mm(10), ends: 'inside-covers',
    pageCount: { min: 2, max: 100, step: 2 },
  }),
  spreads: ({ page }) => ({
    photo: page({
      label: 'Photo page', boxes: { hero: box.photo('Photo') },
      render: ctx => <Page>
        <ctx.PhotoBox id="hero" rect={ctx.geometry.page('bleed')} />
      </Page>,
    }),
    story: page({
      label: 'Story page', parameters: { heading: p.string({ label: 'Heading', default: '' }) },
      boxes: { body: box.markdown('Story') },
      render: ctx => {
        const at = ctx.geometry.design({ width: 200, height: 200 });
        return <Page>
          <ctx.Text parameter="heading" rect={at.page(15, 15, 170, 25)} />
          <ctx.MarkdownBox id="body" rect={at.page(15, 45, 170, 140)} />
        </Page>;
      },
    }),
  }),
});
```

## Declaring and rendering a page

A page layout's `label` names its tile in the sidebar, which shows about 10 characters at a usual width; see [Layout families](layout-families.md) for naming short labels. `page()` sets `span: 'page'` and types the layout's parameters, boxes, elements, edit paths and document parameters like `spread()`. Page and spread layouts share the `spreads` record, so every layout ID must be unique. A page can declare the same parameters, controls, boxes, elements, anchors, credits, family and variant tags as a spread. Optional `sides: ['left']` or `sides: ['right']` restricts a facing page's placement; omit it to allow both sides.

Page coordinates start at that page's left trim edge. `ctx.geometry.page(area?)` returns its trim, safe or bleed rectangle; `ctx.geometry.design(canvas).page(x, y, width, height)` scales a design into those local coordinates. `ctx.geometry.spread()` and requests for the facing page's geometry throw. In a `page()` layout `ctx.geometry.spread()` is also a type error. `ctx.geometry.page('right')` is not, since the same layout may be on the right: on the left page it throws. Leave the side out, and the area is that of the page being drawn. Use `ctx.side` (`'left'`, `'right'`, or `'page'` without facing pages) to mirror artwork when needed. `<Page>` exposes the same value as `data-side` and supplies the side's outside/binding safe and bleed variables.

`ctx.pageNumbers` contains only this page's number: `{ left }`, `{ right }`, or `{ number }` without facing pages. A page reads only its own parameters, boxes and elements directly, and can inspect the facing page's measured layout on a split sheet through `ctx.facing()`. The whole-book index remains available through `ctx.book`; anchors and credits declared by a page belong to that page, regardless of a declaration's `side`. Text flow visits the left page first, then the right, using each page's own `flowOrder`. Identical box IDs on the two pages are independent boxes.

## Aligning with the facing page

Included in the contract-1 baseline as `facing-page`; no `requires` entry is needed.

On a split sheet with two facing pages, a page layout can call `ctx.facing()` to read the facing page's resolved parameters and measured box and element geometry, so photo edges, captions and rules line up across the fold without duplicating the facing layout's math:

```tsx
storyBleed: page({
  label: 'Story under bleed photo',
  parameters: {
    photoHeight: p.enum({ label: 'Photo height', default: 'facing', options: ['facing', 'tall'] }),
  },
  boxes: { hero: box.photo('Photo'), body: box.markdown('Story') },
  render: (ctx) => {
    const bleed = ctx.geometry.page('bleed');
    const safe = ctx.geometry.page('safe');
    const facing = ctx.params.photoHeight === 'facing' ? ctx.facing() : undefined;
    const edges = facing
      ? Object.values(facing.boxes)
          .filter((b) => b.kind === 'photo')
          .map((b) => b.rect.y + b.rect.height)
          .filter((y) => y >= safe.y + safe.height / 2 && y <= safe.y + safe.height - 40)
      : [];
    const photoBottom = edges[0] ?? safe.y + safe.height * 0.7;
    return <Page>
      <ctx.PhotoBox id="hero" rect={{ ...bleed, height: photoBottom - bleed.y }} />
      <ctx.MarkdownBox id="body" rect={{ ...safe, y: photoBottom + 8, height: safe.y + safe.height - photoBottom - 8 }} />
    </Page>;
  },
}),
```

```ts
type FacingBox = {
  readonly kind: 'photo' | 'markdown';
  readonly rect: Rect;                  // facing page-local mm (origin at trim top-left)
  readonly rects?: readonly Rect[];     // all rectangles of a multi-rect MarkdownBox, in flow order
  readonly captionRect?: Rect;          // rendered <ctx.Caption> bounds, when drawn
  readonly photo?: Readonly<Photo> | null;  // only on photo boxes
  readonly params: Values;              // resolved box parameters (defaults applied)
};
type FacingElement = {
  readonly rect: Rect;                  // facing page-local mm
  readonly params: Values;              // resolved element parameters (defaults applied)
};
type FacingPage = {
  readonly layout: string;
  readonly side: 'left' | 'right';
  readonly params: Values;              // resolved page parameters (defaults applied)
  readonly boxes: Readonly<Record<string, FacingBox>>;
  readonly elements: Readonly<Record<string, FacingElement>>;
};
```

- **Coordinates.** Every `rect`, `rects` entry and `captionRect` is measured in the facing page's own page-local millimetres (origin at trim top-left, rounded to 0.01 mm). Vertical positions (`y`, `height`) match directly across the fold; for spine-symmetric horizontal coordinates, mirror a rectangle with `ctx.geometry.mirror(rect)`.
- **Boxes, sets and elements.** `boxes` lists every drawn photo and Markdown box by ID; a photo set's shown items appear under their item keys. `elements` lists every drawn `<ctx.Element>` by ID. The returned object is frozen.
- **When `ctx.facing()` returns `undefined`.** It returns `undefined` in spread layouts, on single pages at a book end, in formats without facing pages, beside a blank page, during the first pass before measurement, and when both pages of a sheet call `ctx.facing()`. Always fall back to a default position when it returns `undefined`.
- **Two-pass rendering and cycles.** ImageFlow renders spreads in a single pass when no page calls `ctx.facing()`. When one side of a split sheet calls `ctx.facing()`, ImageFlow measures the opposite page after fonts settle and re-renders only the requesting page with the measured `FacingPage` (deferring `<RenderedImage>` starts until pass 2 settles). Call `ctx.facing()` only when the current parameters actually need it (for example inside `if (ctx.params.photoHeight === 'facing')`), so pages using a fixed setting skip the second pass and do not form a cycle. If both sides of a sheet call `ctx.facing()`, both keep `undefined` and the Book check warns `facing-cycle`.
- **Previews and invalidation.** Layout-picker previews measure the selected sheet's facing page when a candidate calls `ctx.facing()`, and any change to the facing page's layout, parameters or photos re-renders the sheet. Fixtures render a page opposite a blank page, so `ctx.facing()` returns `undefined` there and tests the fallback.

## A page in the other colour theme

A template that keeps its colours in CSS variables can turn a single page dark in a light book. The variables have to be set again on the page's own root, above everything that reads them, and so do the properties that were already computed further up, such as `color`. A component that chooses colours in JavaScript does not see the variables: give it the page's theme.

```tsx
// styles.css: .theme-light { --paper: #f5f1e8; --ink: #1f2b25; }  .theme-dark { --paper: #1b1c1a; --ink: #ece6da; }
//             .sheet { background: var(--paper); color: var(--ink); }
night: page({
  label: 'Night', boxes: { body: box.markdown('Story') },
  parameters: { theme: p.enum({ label: 'Colours', default: 'dark', options: { book: 'As the book', dark: 'Dark', light: 'Light' } }) },
  elements: { map: element('Map', { parameters: mapParameters }) },
  render: ctx => {
    const theme = ctx.params.theme === 'book' ? ctx.document.theme : ctx.params.theme;
    const safe = ctx.geometry.page('safe');
    const map = { ...safe, height: safe.height / 2 };
    return <Page className={'sheet theme-' + theme}>
      <MapView values={ctx.elements.map.params} rect={map} theme={theme} Element={ctx.Element} />
      <ctx.MarkdownBox id="body" rect={{ ...safe, y: safe.y + map.height + 6, height: safe.height - map.height - 6 }} />
    </Page>;
  },
}),
```

The starter's `MapView` has such a `theme` prop, and its **Book** and **Lines** styles follow it. Check the page opposite a light one: a dark background should run to the bleed on its three outer sides and end at the fold.

## Choosing pages in the editor

Click either half of a sheet to select that side. The Inspector shows **Left page** or **Right page** once a spread is split, with that page's settings and content. Left/right arrows move through pages; thumbnails, reorder, duplicate and delete still operate on whole sheets.

The layout browser shows all designs in one grid: two double-page designs or four single-page designs fit across, with equal gaps. A patterned blank-page tile sits in the same grid. Choosing a page design splits a full spread: the selected side gets the chosen design, and the facing side restores its remembered page or starts blank. With a whole sheet selected, the target is the left page. Dragging a layout onto a half uses the drop position. Page designs keep the same positions when the selected side changes. Designs with a side restriction remain visible but disabled on the other side. A page preview shows one page; assistive descriptions explain content moves and replacements without hover tooltips.

Choosing a spread layout merges the two pages into one layout. **Blank page** clears the selected full-sheet side's layout while keeping its stored content. **Book → Swap Pages** exchanges the complete page states; it is enabled only when each layout permits the opposite side. Each action is one Undo step. When both page layouts declare a setting with the same key and the same choices, the Inspector says under it where the facing page has another value, and its context menu has **Apply to Both Pages**; labels and defaults may differ. See [Switching layouts](switching-layouts.md) for content transfer rules.

Opening and closing units in a `single-pages` format use ordinary page layouts that allow the required side, without creating a split sheet. A template with only page designs can start a facing book and add sheets: a full sheet begins with a design on an allowed side and a blank facing page. The platform blank-page choice is currently offered for full-sheet positions.

## Testing and automation

The editor supports page selection, page settings and source assignment, cropping, inline text and element editors, layout changes, content recovery, Undo, saving/reopening and PDF export. To test a reusable design, place it on both sides, edit just one page, switch or merge layouts, Undo, save/reopen, and export. Test each allowed side in every offered format; synthetic layout fixtures also render page designs on their allowed sides.

MCP content commands accept `page: 'left' | 'right'` beside the sheet's `spread` ID for split sheets. This applies to parameters (including list items), source assignments, crops, clearing boxes and each endpoint of `swap_content`. `scope: 'spread'` means the selected page's layout parameters when `page` is present. Omit `page` for document parameters, book ends and non-facing units. Unaddressed content commands on split sheets return `SPREAD_SHOWN_AS_PAGES`; page addressing on an unsplit unit is rejected.

Use `switch_layout` with `page` to split a full facing sheet or change its selected side, or choose a spread layout to merge it. The selected side wins when merging. `clear_page` shows a blank side while retaining content for recovery; `swap_pages` exchanges page states if their side restrictions allow it. `insert_page_pair` inserts a sheet with `pages.left` and/or `pages.right`, each with a `definition`, optional `params`, `boxes` and `elements`; a side that is omitted, or an empty object, is blank, and both may be: `{"left":{},"right":{}}`. It supports `after` and `ref` like `insert_spread`. Whole-sheet duplicate, move and remove commands also work on split sheets. All commands retain the normal revision checks, atomic batches, drafts and shared Undo.

`inspect_book(view: 'parameters')` returns `pageDeclarations.left/right` for a split sheet (null for a blank page), beside its saved `pages` values. It does not label hidden spread declarations as visible. Element inspection accepts `page`; whole-sheet inspection includes each measured node's page. Detail previews use `{ spread, page, box }` or `{ spread, page, element }`, so identical IDs on facing pages stay separate. Whole-page preview targets still use `{ spread, side }`, or a physical `{ page: number }` with `expectedRevision`.
