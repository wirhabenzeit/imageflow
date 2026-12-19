# Boxes and elements

- `boxes` declares content boxes. `type: 'photo'` accepts a photo from the photo index; `type: 'markdown'` accepts a Markdown file; `type: 'photoSet'` holds any number of photos in order ([Photo sets](#photo-sets)). Boxes may declare their own `parameters`.
- Markdown boxes on a spread need a unique `flowOrder` when the spread has more than one. Continuation follows project spread order, then `flowOrder`.
- `elements` declares generated artwork (calendar, ornaments with options) that has parameters but no assigned content.
- Identifiers are stable keys: renaming one is a breaking change for projects using the template.

## Photo sets

A photo set holds any number of photos, in an order the user chooses. Use it where a layout takes "as many photos as there are", such as one row per day of a trip, instead of a pool of numbered photo boxes. The starter's *Day by day* layouts are the worked example; trimmed:

```tsx
const dayPhotos = (max: number) => box.photoSet('Photos', { max });

dayByDay: spread({
  label: 'Day by day', boxes: { days: dayPhotos(60) },
  render: (ctx) => {
    const items = ctx.boxes.days.items;          // [{ id, photo, params }], the first 60 in saved order
    const rows = dayRows(items);                 // the template's own arrangement: by capture time, one row per day
    return <Spread>
      {rows.flatMap((row) => row.photos.map(({ item, rect, time }) => [
        <ctx.PhotoBox key={item.id} id="days" item={item.id} rect={rect} />,
        item.photo?.captured && <span key={'time:' + item.id} style={ctx.geometry.css(time)}>{item.photo.captured.dateTime.slice(11, 16)}</span>,
      ]))}
      <ctx.PhotoSetTarget id="days" rect={rows.free} />
    </Spread>;
  },
}),
dayByDayPage: page({ label: 'Days', boxes: { days: dayPhotos(36) }, render: … }),
```

- **Declaration.** `box.photoSet(label, { min, max, parameters, controls, bar })`. `min` and `max` are optional whole numbers, at least 0, and `min` must not exceed `max`. Without `max` the set takes any number of photos.
- **Items.** `ctx.boxes.days.items` lists the items the layout shows, in their saved order: each has its key `id`, its `photo` (`null` when the photo is missing) and `params`. The order is the user's; sort the items in the render, as the starter sorts by `photo.captured`, when the layout has an order of its own. A set without items has `items: []`.
- **Drawing.** Draw each item once, with `<ctx.PhotoBox id="days" item={item.id} />`, and its caption with `<ctx.Caption box="days" item={item.id} />`. An item is a photo box in every other way: it is selected, cropped, dragged and checked like one, and its crop belongs to the layout, as a box's does. A set item drawn twice or not at all fails the render, as a box does.
- **Where photos go in.** `<ctx.PhotoSetTarget id="days" rect={…} />` marks a place where dropped photos join the set. It is drawn on the canvas only, as a drop target with "Drop photos"; layout previews show a photo glyph there, and thumbnails, the Book check and export draw nothing. Give it a place that stays free, such as the space after the last row, so a set always has one, and the whole free area while the set is empty. A drop on any item of the set adds to the set as well, and never replaces the item.
- **`min` and `max`.** The layout shows the first `max` items. Items beyond `max` stay stored, are not drawn, and the Book check warns with `photo-set-over-max` until some are removed or the spread switches to a layout that shows more. This is the rule for rejected parameter values: nothing is deleted because a layout cannot show it. A set with fewer items than `min` is a `photo-set-below-min` warning. An item never counts as an empty photo box (`photo-box-empty`), and a set with no items prints nothing without a warning unless `min` asks for some.
- **Item keys.** ImageFlow gives each item a key of its own, the set's ID, a hyphen and eight random letters or digits, such as `days-k3f9a2bq`. The key is the item's identity: its crops, focus and parameters stay with it when the items are reordered, and commands address it by its key (`move_set_item`, `set_crop`; see [Project commands](project-commands.md)). Never derive meaning from a key or its order; read the order from `items`.
- **Per-item parameters.** `parameters` on a set are declared once and set per item: `item.params.caption` is this item's value. Their edit paths name the item's key, `` ctx.edit(`boxes.${item.id}.caption`) `` and `` <ctx.Text parameter={`boxes.${item.id}.caption`} /> ``; `PhotoBox` marks an item's parameters itself, as it marks a box's.
- **What throws.** `PhotoBox` or `Caption` with a set's ID and no `item`, with an `item` the set does not show (an item beyond `max`, or a key of another set), or with `item` on a photo box; and `PhotoSetTarget` with an ID that is not a set of the layout. Each fails the spread's render with a message that names the component and the ID.
- **Same ID, same type.** A set ID is a box ID: in every layout that declares it, it is a photo set, and layouts that declare it share its items ([Switching layouts](switching-layouts.md)). `min`, `max`, the label and the parameters' constraints may differ between them.
- **Spreads and pages only.** A cover layout that declares a photo set fails to load: declare photo boxes on the cover.
- **Saved data.** A book that uses a set is saved in book format 7: `sets` holds each set's item keys in order, and `boxes` each item's box state ([Stored project data](stored-data.md#photo-sets)). A set without items has no entry, so a template that declares sets changes nothing for books that never fill one.

## Text metadata

A Markdown source may start with a YAML header. ImageFlow leaves it out of the flowed text and gives its fields to every box the text flows through as `ctx.boxes[id].text.meta`, so a chapter's title, a palette or the places a map marks travel with the file that holds the chapter:

```markdown
---
title: Crossing the Alps
eyebrow: Field notes
places:
  - { name: Bergün, latitude: 46.63, longitude: 9.75 }
  - { name: Albula Pass, latitude: 46.58, longitude: 9.84 }
---

We left before sunrise…
```

```tsx
render: (ctx) => {
  const text = ctx.boxes.story.text;
  const title = typeof text?.meta.title === 'string' ? text.meta.title : undefined;
  return <Spread>
    {text?.part === 1 && title && <h1 className="opener">{title}</h1>}
    {text && text.part > 1 && title && <header className="running">{title}</header>}
    <ctx.MarkdownBox id="story" />
  </Spread>;
},
```

- **Recognising a header.** The first line of the file is exactly `---`, a later line is `---` or `...`, and the lines between are a YAML mapping. Anything else, such as a file that starts with a thematic break followed by a paragraph, stays Markdown. A file that starts `---`, then `key: value` lines and `---`, is a header even though it would otherwise read as a rule and a heading.
- **Values.** `meta` holds what JSON can: strings, numbers, booleans, `null`, lists and objects. YAML 1.2's core schema applies, so `2024-05-01` and `no` stay strings. A source without a header has `meta: {}`. ImageFlow does not check the fields, except `lang` (below): read the keys your layout understands, check their shape, and fall back to the layout's normal rendering otherwise. Report a field you cannot use with [`issue()`](template-findings.md#template-findings).
- **One source, every box.** `meta` is read from the saved file before any spread renders and is the same object for every box of the chain, whatever the flow puts in it, so a layout may size or style its boxes from it. Two sources on a spread each keep their own `meta`; the layout decides which one, if any, styles the page around them. Other pages read it through [`ctx.book.texts`](anchors-and-index.md#texts), and `anchors` through `boxes`. In layout previews a Markdown box has no flow position, so its `text` is `null` there.
- **Common fields.** The app reads two fields to name a text: `title` heads its tile in the Texts tab and names it in menus, the Inspector and the Book check, unless the text starts with a heading, and `date` (`2026-11-03`) tells days apart in menus. Use them for those meanings, so the texts of a book, written in ImageFlow or in an app such as Obsidian, behave the same in every template: the starter shows `title` above a story and marks the `places` (`[{ name, latitude, longitude }, …]`) on its inset map.
- **Language.** One field is ImageFlow's own: `lang`, a BCP 47 tag such as `lang: fr`, sets the language of the text in every box it flows through, over the box's own `lang` and the template's `language`, so hyphenation follows it ([Language and hyphenation](css-contract.md#language-and-hyphenation)). A value that is not a language tag is a `text-lang-invalid` warning on the text's first box, and the text keeps the box's language. It stays in `meta` like any other field.
- **Unreadable headers.** A header whose YAML cannot be read is a `text-frontmatter-invalid` warning on the text's first box. The header is still left out of the text, and `meta` is `{}`.
- **Editing.** ImageFlow does not change the header. Edit it in the Markdown editor or the linked file.

## Composing a text

A `MarkdownBox` flows its Markdown as it is. A composition shapes the text first: a function in the template's `compositions` that receives the text's top-level blocks and returns what flows. It can add an element before or after the blocks, replace a block with its own element, or put several blocks in one. A Markdown box names the composition for the text that starts in it:

```tsx
export default defineTemplate({
  // …
  compositions: {
    story: ({ blocks, meta }) => <>
      {meta.date && <p className="story-date" data-keep-next>{String(meta.date)}</p>}
      <h3>{String(meta.title ?? '')}</h3>
      {blocks.map((block) => block.type === 'heading' && block.depth === 2
        ? <div key={block.key} className="day-head" data-keep-next>
            <span className="day">{block.text.split(' · ')[0]}</span>
            <h3>{block.text.split(' · ')[1] ?? block.content}</h3>
          </div>
        : block.node)}
      <p className="end-mark">❦</p>
    </>,
  },
  spreads: ({ spread }) => ({
    story: spread({
      label: 'Story',
      boxes: { body: box.markdown('Story', { composition: 'story' }) },
      render: (ctx) => <Spread><ctx.MarkdownBox id="body" /></Spread>,
    }),
  }),
});
```

- **Blocks.** Each block has a `type` (`paragraph`, `heading`, `blockquote`, `list` or `rule`), a heading's `depth`, a list's `ordered`, its `text` without Markdown syntax, and a `key`. `block.node` is the block as ImageFlow renders it; `block.content` is what is inside it, such as a heading's formatted words, for your own element. Place a block once. The Markdown stays plain: read what you need from a heading's `text`, or from the header through `meta`.
- **What it reads.** A composition receives the text (`blocks`, `meta`) and the document settings (`document`), never a spread: a text has one structure wherever it is placed, and no spread parameter can change pages further on. A text that needs another structure names it in its header, and the composition reads `meta`; a layout that needs another names another composition.
- **Which composition.** The box a text starts in decides for the whole text, and the result flows through the chain, so an element before the blocks appears where the text starts and one after them where it ends. Give the boxes a text continues in the same `composition`, so their CSS meets the structure it expects. When a later box of the chain names another, or none, the Book check warns with `text-composition-mixed`; the text keeps the first. Moving a text's start to a layout with another composition therefore restructures the whole text.
- **Flow.** What a composition returns is measured, broken across columns and boxes and counted towards overflow like Markdown. Return block elements (`p`, headings, `div`, `blockquote`, lists) next to each other. An element marked `data-keep-next` stays whole and with the one after it, as a heading does, and a run of them stays together: a date, its title and the paragraph below. A run that begins a box too small for it stays where it is, and may then split. An element split across two boxes gets `.split` and `.cont` like a Markdown block; set `break-inside: avoid` on one that must not split.
- **Static.** A composition renders once per text, off the page, before the flow. Use plain elements and your own helper components. Content that arrives later — such as a `<RenderedImage>` or an `<img>` without fixed dimensions (images are decoded before the flow runs) — and platform components (`PhotoBox`, `MarkdownBox`, `Element`, `ctx.Text`) are not supported inside it.
- **Errors.** A composition that throws is a `text-composition-failed` error on the text's first box, and the text flows as plain Markdown until it is fixed. A box that names a composition the template does not declare fails the template's validation.

## One box over several rectangles

`rects` draws one Markdown box over several rectangles, such as the two pages of a spread, so a text can run across the fold without two boxes and a `flowOrder` pairing:

```tsx
const left = ctx.geometry.page('left', 'safe');
const right = ctx.geometry.page('right', 'safe');
// A text spread: both pages in full.
<ctx.MarkdownBox id="body" columns={2} rects={[left, right]} />
// An opener band: the text sits in the bottom quarter of both pages, level below the head that opens it.
<ctx.MarkdownBox id="body" columns={2} rects={[bandLeft, bandRight]} alignHeads />
```

- **One box.** There is one ID, one label, one text assignment and one drop target. The text cannot differ between the rectangles, and `text.part` counts the box once. `rect` and `rects` are mutually exclusive; `className` and `style` apply to every rectangle.
- **Flow.** Text runs down the columns of the first rectangle, then those of the next, then continues in the next box that holds the same text, as with chained boxes. Every rectangle has `columns` columns. Rectangles may differ in size and position; the space between pages is whatever lies between the rectangles, so it can differ from the column gap.
- **Without `alignHeads`** each rectangle behaves like a box of its own in a chain. A head (an element with `column-span: all`, such as a composition's day head) spans the columns of the rectangle it lands in and moves nothing else, so facing pages keep the same top line and only the page a head opens is lowered. This is the usual setting for running text, where heads fall wherever the text breaks.
- **With `alignHeads`,** a head that opens the box, as the first thing in its first rectangle, leaves the same room at the top of every other rectangle, so the columns on all pages start on one line below it. The room is the head's full height: its padding and its bottom margin count. A later rectangle that itself opens with a head grows that head to the same height instead of adding a gap. Use it for opener bands, where the head belongs to the whole band. Give heads and text whole baseline-grid lines (a head of three lines, text in the same line height) and the columns stay on the grid across the fold.
- **Only a head that opens the box counts.** A head in the middle of a rectangle, or at the top of a later rectangle, spans that rectangle's columns and does not change the others. The room costs capacity: a text that just fitted may now need another box. A later rectangle that is too short for the room holds no text, the text goes on in the next rectangle or box, and the Book check warns with `text-band-too-tall`. A rectangle the text never reaches gets no room.
- **Column fill.** Columns fill top to bottom and the text continues in the next rectangle, as in chained boxes; the platform sets this, so a template's `column-fill` has no effect. A short text therefore fills the first rectangle's columns before the next. Balancing across rectangles is not supported.
- **Existing books.** A book made with two boxes (`body` and `bodyMore`) keeps the second assignment when a spread switches to a layout with one box over two rectangles: what a layout does not show stays with the spread, `switch_layout` reports it as kept, and only the box the layout draws flows. `clear_box` discards the leftover assignment; switching back shows both boxes again. IDs are identity, so renaming `body` or dropping `bodyMore` from a template is a breaking change for books that use them.
