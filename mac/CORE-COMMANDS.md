# The commands of the document core, and what is still to port

`src/project-commands.ts` has 28 operations; the tables say which are ported. The editor's drop, `drag_content`, is a command here that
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
| `insert_page_pair` | yes | spreads | own | |
| `duplicate_spread` | yes | spreads | own | |
| `clear_page` | yes | spreads | own | |
| `swap_pages` | yes | spreads | own | |
| `move_spreads` (new) | no | spreads | own | A whole order checked at once, before the `moveSpread`s that make it: single moves can pass through an order the format forbids |

## Values: `ValueCommands.swift`

| Command | Ported | Changes | Editor | Still needed |
| --- | --- | --- | --- | --- |
| `set_title` | yes | book | own | |
| `select_format` | yes | book, cover | own | |
| `set_parameter` | yes | book, spreads, cover | own | |
| `reset_parameter` | yes | book, spreads, cover | own | |
| `insert_list_item`, `update_list_item`, `remove_list_item`, `move_list_item` | yes | book, spreads, cover | own, as a whole list | |
| `set_import_mode` (new) | yes | book | own | No operation of the TypeScript rules |

## Boxes: `BoxCommands.swift`

| Command | Ported | Changes | Editor | Still needed |
| --- | --- | --- | --- | --- |
| `swap_content` | yes | spreads, cover | own | |
| `drag_content` (not in TypeScript) | yes | spreads | own | |
| `assign_source` | yes | spreads, cover | own | |
| `clear_box` | yes | spreads, cover | own | |
| `set_crop` | yes | spreads, cover | own | |
| `add_set_items`, `remove_set_item`, `move_set_item` | yes | spreads | own | |
| `place_kept`, `discard_kept` | yes | spreads, cover | own | |

## Sources: `SourceCommands.swift`

| Command | Ported | Changes | Editor | Still needed |
| --- | --- | --- | --- | --- |
| `add_sources` (new) | yes | photos, texts, files; puts sources in | own, `addProvided` and `addFile` of `desktop/project.ts` | The app copies or approves the files first. No operation of the TypeScript rules, so agents cannot send it there |
| `relocate_sources` (new) | yes | photos, texts, files; says where originals are, that a text or file has another name in the book's folder, or that the book has a copy now | own, `reference` of `desktop/source-actions.ts` | No step of Undo, so no other operation may be in the batch. No operation of the TypeScript rules |
| `set_photo_metadata` | yes | photos | own | |
| `replace_source` | yes | spreads, cover, photos | – | The app has to pass `originals` (`RulesContext`); `SwiftBookRules` refuses it without them |
| `remove_sources` | yes | spreads, cover, book, photos, texts, files; takes sources out | own, in `desktop/source-actions.ts` | |
| `set_text_dialect` (new) | yes | texts | own | No operation of the TypeScript rules |

What is still needed is needed inside one group only, so it goes into a file of that group, as an extension of
`CommandRun` where commands share it.

The new commands have no TypeScript operation, so their cases need the editor's own functions as the reference. Such a step is
an `EditorCommand` of `Generator/edits/cases.ts`: the operation as Swift gets it, a function that changes the files as the
editor does, and the answer Swift has to give. `drag_content.ts` makes its cases with it.
