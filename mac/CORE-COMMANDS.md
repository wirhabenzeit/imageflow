# The commands of the document core, and what is still to port

`src/project-commands.ts` has 26 operations; the tables say which are ported. The editor's drop, `drag_content`, is a command here that
the TypeScript rules do not have. An operation that is not ported is refused as `UNSUPPORTED_OPERATION`.
How to add one: [mac/README.md](README.md#adding-a-command).

The remaining ones form four groups. Each group has its own list file and its own block in the generator's `edits/index.ts`,
so four people can work at once without editing the same Swift file.

The groups share `CommandRun.swift`, `cases.ts`, `operations.ts` and `inserts.ts` (the last three in `Generator/edits/`). **A group
does not edit them.** A change to the two last changes the fixtures of every command, as they pick the operations at random. What a
group needs beyond them goes into a file of its own.

- **Changes** names what the command writes: *spreads*, *cover*, *book* (title, format, settings, document parameters),
  *photos*, *texts*, *files*. "Takes sources out" means the step has a membership that Undo and Redo go by.
- **Editor**: the page sends none of these operations today; only agents do. *own* means that it has the same effect by its
  own `edit()` (section 5 of `spikes/swift-edit-path/REPORT.md`, branch `spike-swift-edit-path`), *–* that it has not.

## Spreads: `Sources/BookCore/Commands/SpreadCommands.swift`

| Command | Ported | Changes | Editor | Still needed |
| --- | --- | --- | --- | --- |
| `insert_spread` | yes | spreads | own | |
| `move_spread` | yes | spreads | own | |
| `remove_spread` | yes | spreads | own | |
| `switch_layout` | yes | spreads, cover | own | |
| `insert_page_pair` | no | spreads | own | Nothing shared: `InitialContent` for each page, `SpreadInsertion`, `insertSpread` |
| `duplicate_spread` | no | spreads | own | Nothing shared: `SpreadInsertion` with the original as the default place, `insertSpread` |
| `clear_page` | no | spreads | own | Nothing shared: `LayoutPlanner` makes a page blank already (`blank-pages.json`) |
| `swap_pages` | no | spreads | own | `swapPages` of `src/layouts.ts` |
| `move_spreads` (new) | no | spreads | own | A whole order checked at once, before the `moveSpread`s that make it: single moves can pass through an order the format forbids |

## Values: `ValueCommands.swift`

| Command | Ported | Changes | Editor | Still needed |
| --- | --- | --- | --- | --- |
| `set_title` | yes | book | own | |
| `select_format` | yes | book, cover | own | |
| `set_parameter` | yes | book, spreads, cover | own | |
| `reset_parameter` | no | book, spreads, cover | own | The place of a parameter without its declaration (`parameterLocation`), now private to `SetParameter.swift`; `setParameter` with nil does the rest |
| `insert_list_item`, `update_list_item`, `remove_list_item`, `move_list_item` | no | book, spreads, cover | own, as a whole list | The same; the saved or default list and new item IDs (`newItemId`), for these four |
| `set_import_mode` (new) | no | book | own | Nothing shared: `set(importMode:)` |

## Boxes: `BoxCommands.swift`

| Command | Ported | Changes | Editor | Still needed |
| --- | --- | --- | --- | --- |
| `swap_content` | yes | spreads, cover | own | |
| `drag_content` (not in TypeScript) | yes | spreads | own | |
| `assign_source` | no | spreads, cover | own | Nothing shared: `require(_:_:toAccept:)`, `requireSource`, `leftUnchanged` |
| `clear_box` | no | spreads, cover | own | `discardContent` |
| `set_crop` | no | spreads, cover | own | `reorient` and `setPlacement`: crops and focus follow a turned picture |
| `add_set_items`, `remove_set_item`, `move_set_item` | no | spreads | own | `findSet`, `findItem` and `setRoom`, for these three; keys come from `PhotoSetEdit.newKey` |
| `place_kept_content`, `discard_kept_content` (new) | no | spreads | own | Nothing shared: `storedBoxes` of `LayoutPlan.swift` finds every box a spread stores, shown or not |

## Sources: `SourceCommands.swift`

| Command | Ported | Changes | Editor | Still needed |
| --- | --- | --- | --- | --- |
| `set_photo_metadata` | no | photos | own | Where a photo is used (`usersOf`) |
| `replace_source` | no | spreads, cover, photos | – | Where sources are used, shown or set aside (`placesOf`), `listedPlaces`; `run.originals` has the pixel sizes and captions |
| `remove_sources` | no | spreads, cover, book, photos, texts, files; takes sources out | own, in `desktop/source-actions.ts` | `placesOf`, `removeFromBook`, `assetUsage`; `save(photos:)` and its like and `save(parameters:)` are there |
| `set_text_dialect` (new) | no | texts | own | Nothing shared: `withDialect` of `LiveBook.swift`, `save(texts:)` |

What is still needed is needed inside one group only, so it goes into a file of that group, as an extension of
`CommandRun` where commands share it.

The new commands have no TypeScript operation, so their cases need the editor's own functions as the reference. Such a step is
an `EditorCommand` of `Generator/edits/cases.ts`: the operation as Swift gets it, a function that changes the files as the
editor does, and the answer Swift has to give. `drag_content.ts` makes its cases with it.
