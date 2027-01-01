# Project commands and preview targets

Pass these operations to `apply_book_changes` with `project`, `expectedRevision`, a unique `idempotencyKey`, and an Undo `label`. The same operations work in `check_book.draft.operations` with `project` and `expectedRevision`. With `draft.template`, they may use what changed template files declare ([Authoring workflow](authoring-workflow.md#verifying)). A batch holds 1–100 operations in execution order. Use `dryRun: true` to validate without saving.

Use layout, format and parameter IDs from `get_authoring_context`; use spread and source IDs from `inspect_book`. A command that creates a spread can name it with `"ref":"chapter"`. Later commands and draft preview targets refer to it with the string `"$chapter"`. Use an earlier spread ID or reference in `after`, or use `null` to insert at the start. With no `after`, inserts append, before the closing page of a book that has to close on one, and duplicates follow the original.

## Exterior covers

Pass `cover: true` where a layout, box, or element operation would otherwise name a spread. Use `scope: "cover"` for whole-cover parameters. Run these operations as a batch or check them as a draft.

```json
[
  { "op": "switch_layout", "cover": true, "definition": "wrapPhoto" },
  { "op": "set_parameter", "scope": "cover", "key": "title", "value": "Along the coast" },
  { "op": "assign_source", "cover": true, "box": "hero", "kind": "photo", "source": "registered-photo-id" }
]
```

## Layout and book operations

| Operation | Example |
| --- | --- |
| Set the title | `{"op":"set_title","title":"Kyrgyzstan"}` |
| Choose a print format | `{"op":"select_format","format":"portrait"}` |
| Insert a spread | `{"op":"insert_spread","definition":"story","after":"arrival","ref":"chapter","params":{"heading":"Chapter One"}}` |
| Insert two independent facing pages | `{"op":"insert_page_pair","after":"$chapter","ref":"pair","pages":{"left":{"definition":"story"},"right":{"definition":"photo"}}}` |
| Clear one page of a split sheet, keeping its saved content | `{"op":"clear_page","spread":"$pair","page":"left"}` |
| Exchange the two pages of a split sheet | `{"op":"swap_pages","spread":"$pair"}` |
| Duplicate a spread | `{"op":"duplicate_spread","spread":"$chapter","ref":"copy"}` |
| Move a spread | `{"op":"move_spread","spread":"$copy","after":null}` |
| Remove a spread | `{"op":"remove_spread","spread":"$copy"}` |
| Switch a layout or family variant | `{"op":"switch_layout","spread":"$pair","page":"right","definition":"photo-framed"}` |

Spread and page inserts can supply initial `params`, `boxes` and `elements` by ID. In a page pair, omit a side to leave it blank. See [Page layouts](page-layouts.md) and [Switching layouts](switching-layouts.md) for compatible placements and saved content.

The result's `affectedSpreads` lists the inserted, removed, moved or changed spreads in book order. The spreads after an insert, removal or move only change page numbers. A change that affects every spread of a book with more than 12, such as another title or book setting, has `affectedSpreadCount` instead of the list. The renumbered ones are counted in `renumbered`, such as `"41 spreads, now pages 5–86"`, and are not listed. A layout that prints other spreads' page numbers, such as a contents page, can change without being listed: check it when `renumbered` is present. A replayed request (same `idempotencyKey`) leaves `renumbered` out.

## Parameter and list operations

Use `scope:"document"` with just a `key`, or `scope:"spread"` with a `spread` and `key`. Use `scope:"cover"` with just a `key` for a parameter of the cover layout. Use `scope:"box"` or `scope:"element"` with the owning box or element ID in `owner`. Add `page:"left"` or `"right"` when addressing a split page. Omit `page` for unsplit units.

| Operation | Example |
| --- | --- |
| Set a parameter | `{"op":"set_parameter","scope":"element","spread":"$pair","page":"left","owner":"map","key":"track","value":"stage-1"}` |
| Remove a saved value, including one whose declaration was removed | `{"op":"reset_parameter","scope":"document","key":"colophon"}` |
| Append a list item | `{"op":"insert_list_item","scope":"document","key":"credits","item":{"id":"guide","name":"Aida"}}` |
| Change fields on a list item | `{"op":"update_list_item","scope":"document","key":"credits","id":"guide","values":{"name":"Aida A."}}` |
| Move a list item to the start | `{"op":"move_list_item","scope":"document","key":"credits","id":"guide","after":null}` |
| Remove a list item | `{"op":"remove_list_item","scope":"document","key":"credits","id":"guide"}` |

See [Parameters](parameters.md) and [List parameters](list-parameters.md) for value types and list defaults.

## Source, crop and metadata operations

| Operation | Example |
| --- | --- |
| Assign a photo or Markdown source | `{"op":"assign_source","spread":"$pair","page":"right","box":"hero","kind":"photo","source":"photo-1"}` |
| Clear a box | `{"op":"clear_box","spread":"$pair","page":"right","box":"hero"}` |
| Place content set aside in an empty box | `{"op":"place_kept","spread":"coast","item":{"location":"spread","box":"second","source":"ridge"},"to":{"box":"hero"}}` |
| Discard content set aside | `{"op":"discard_kept","spread":"coast","item":{"location":"left","box":"hero","source":"ridge","displaced":0}}` |
| Replace a photo everywhere | `{"op":"replace_source","source":"photo-1","with":"photo-2"}` |
| Remove sources from the book | `{"op":"remove_sources","kind":"photo","sources":["photo-1","photo-3"]}` |
| Exchange content between boxes | `{"op":"swap_content","from":{"spread":"arrival","box":"hero"},"to":{"spread":"$pair","page":"right","box":"hero"}}` |
| Set a photo crop, and optionally turn (`rotation`: 0, 90, 180 or 270 degrees clockwise) or `mirror` the photo in its box | `{"op":"set_crop","spread":"arrival","box":"hero","centerX":0.5,"centerY":0.5,"zoom":1.25,"rotation":90}` |
| Turn the photo in a box a quarter to the `left` or `right`, or flip it (`flip-horizontal`, `flip-vertical`), from how it stands now. Its crops in every layout keep the same part of the picture in view | `{"op":"turn_photo","spread":"arrival","box":"hero","by":"right"}` |
| Update or clear photo metadata | `{"op":"set_photo_metadata","photo":"photo-1","values":{"caption":"First morning","credit":null}}` |

`replace_source` changes every box that holds the photo, on spreads, pages and the cover, also content set aside by a layout change, which `assign_source` cannot reach. Crops and focus stay when the two photos have the same shape (within 1%), and are dropped otherwise. The change names each box under `crop kept`, `crop reset` (a centred fill now) or `no crop saved` (marking those set aside), as many names as fit the change line, then `and N more`. A saved caption is copied to a photo that has none; nothing else of the registry entry moves.

| Add photos to a photo set, before an item or at the end | `{"op":"add_set_items","spread":"arrival","box":"phones","sources":["photo-1","photo-2"]}` |
| Remove an item of a photo set | `{"op":"remove_set_item","spread":"arrival","box":"phones","item":"phones-k3f9a2bq"}` |
| Move an item of a photo set before another, or to the end with `null` | `{"op":"move_set_item","spread":"arrival","box":"phones","item":"phones-k3f9a2bq","before":null}` |

An item of a photo set is addressed by its key, which `inspect_book` lists under `photoSets`: `assign_source`, `set_crop`, `clear_box` and `swap_content` take it as `box`. `add_set_items` is refused as a whole (`SET_FULL`) when the set would hold more than its `max`.

`place_kept` and `discard_kept` name content that a layout change set aside as `inspect_book` lists it under `kept`: `box` is the `id` listed there, `location` and `source` are as listed, and a record with `replaced: true` also takes `displaced`, its index in the `displaced` list of the spread record. If nothing like it is set aside any more, the command is refused (`ITEM_NOT_FOUND`). `to` is a box of the same spread, with `page` on a split one, or of the cover. A box that holds something is refused (`BOX_NOT_EMPTY`) unless `"swap": true` exchanges the two. A photo set is set aside as a whole: it can be discarded but goes in no box.

`remove_sources` takes sources out of the book as **Remove from Book** does: their boxes are cleared, shown or set aside, and files are cleared from the parameters they are assigned to. The change line of a dry run says how many boxes that is. Files in the package and linked originals are not deleted, and one Undo brings everything back.

## Preview targets

Put one of these objects in `check_book.preview.target`. Page-number targets and draft previews require `expectedRevision`.

| Target | Example |
| --- | --- |
| Whole spread | `{"spread":"arrival"}` |
| One page of a spread | `{"spread":"arrival","page":"left"}`; `side` means the same |
| Page by its positive book page number | `{"page":3}` |
| Box close-up, optionally on a split page | `{"spread":"$pair","page":"right","box":"hero"}` |
| Element close-up, optionally on a split page | `{"spread":"$pair","page":"left","element":"map"}` |
| A layout family's picker, as the settings show it; `"page"` on a split sheet, and `"choose"` clicks the control with that label | `{"spread":"arrival","picker":true}` |
| The exterior cover, or one of its boxes or elements | `{"cover":true}`, `{"cover":true,"box":"hero"}` |
| Contact sheet of up to 12 spreads | `{"spreads":["arrival","$pair"],"columns":2}` |

A preview target, `inspect.spread` and `inspect_book`'s `spread` may name a spread by the start of its ID, at least six characters that only one spread starts with. Commands may too, in `spread`, `after`, and the `from` and `to` of `swap_content`. A spread that does not exist fails with `SPREAD_NOT_FOUND`, and another target the book does not have, such as a page number or a box that is not drawn, with `PREVIEW_TARGET_NOT_FOUND`.

Use `side:"page"` for a format without facing pages. Close-ups and `inspect_book` element requests use `page:"left"` or `"right"` to locate a box or element on a split sheet. Contact sheets need a `preview.maxEdge` of at least 128 pixels.
