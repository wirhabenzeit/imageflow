# Stored project data

A spread instance in `project.json`:

```json
{
  "id": "spread-7f3a",
  "definition": "story",
  "params": { "heading": "At the water’s\nedge", "eyebrow": "01 / ARRIVAL" },
  "boxes": {
    "hero": {
      "photo": "ph-2c91",
      "crops": { "story": { "centerX": 0.5, "centerY": 0.45, "zoom": 1.1 } },
      "focus": { "centerX": 0.5, "centerY": 0.45 },
      "params": { "showCaption": true }
    },
    "body": { "text": "tx-arrival" },
    "second": { "photo": "ph-81d0" }
  },
  "elements": {}
}
```

`second` is content a `grid` layout showed; the `story` layout has no `second` box, so it is kept for the next layout that has one. `crops` holds one crop per layout ID; `focus` is the centre of the crop set last.

The project also stores the document parameter values, the template `id` and `version` it was last opened with, the text id → path mapping, and the file id → path mapping for file parameters (`files`). Photo metadata lives in `photos.json`.

## Page states

A spread shown as two pages stores `split: true` and `pages.left`/`pages.right`, each with `definition`, `params`, `boxes` and `elements`. A page without a definition is blank. The spread's own `definition`, `params`, `boxes` and `elements` remain its remembered spread state while the pages are shown. When merged, `split` is removed and the page states remain remembered. Replaced content is stored in `displaced`: entries have `from: 'spread' | 'left' | 'right'`, `box` and the saved box `state`.

The same `hero` ID on the left and right is two assignments, addressed by page. A layout switch can move a whole box state, including focus, box parameters and per-layout crops, between these states. See [Switching layouts](switching-layouts.md) for matching, memory and replacement rules.

## Photo sets

A spread or page state that holds items of a [photo set](boxes-and-elements.md#photo-sets) stores their order in `sets`, by set ID, and each item as an ordinary photo box state in `boxes`, under its key:

```json
{
  "definition": "dayByDay",
  "params": {},
  "sets": { "days": ["days-k3f9a2bq", "days-p0x2c7mw"] },
  "boxes": {
    "days-k3f9a2bq": { "photo": "ph-2c91", "params": {}, "crops": { "dayByDay": { "centerX": 0.5, "centerY": 0.4, "zoom": 1.2 } } },
    "days-p0x2c7mw": { "photo": "ph-81d0", "params": {} }
  },
  "elements": {}
}
```

- **Membership comes from `sets`.** A box state is an item because a set lists its key, never because of the key's spelling. A key is in at most one set of a state, once.
- **An item always holds a photo.** Whatever takes an item's photo away (Remove Photo, `clear_box`, removing the photo from the book, a sync that drops it) removes the item from `boxes` and from its set, so there are no empty items. A set without items has no entry, and `sets` without entries is left out.
- **Format 7.** A book with any `sets` entry, in a spread state or a page state, is saved as book `schemaVersion: 7`; a book without one keeps its lower format. Apps that read only lower formats refuse it rather than dropping the items. The cover has no sets.

`project.json` and `photos.json` keep keys this version does not know when a book is opened and saved, so a field a newer build added without a format bump is not lost. Templates never see such keys, and the keys `__proto__`, `constructor` and `prototype` are refused anywhere in either file.

`project.json` may carry a `bookId` (a UUID) naming the book's lineage across copies. ImageFlow assigns one when a book is created, duplicated or saved as a copy, and to an older book with its first save; ordinary saves, Undo and Redo keep it, and a Finder copy shares it. Templates do not see it; do not edit it.

Any stored page state, split sheet or displaced content requires book `schemaVersion: 2`. Books without them remain format 1. Older apps refuse format 2 rather than dropping page data. Never edit manifests directly while the book is open; use page-addressed MCP commands for these edits ([Page layouts](page-layouts.md)).

Template `openingSpreads` may also declare page pairs for new books. Those declarations use `layout` and optional `params` per side; the created project stores them as `pages` with `definition`, alongside `split: true`. See [Template library](template-library.md).
