# Where the tests of the TypeScript rules went

Until #873, `src/project-commands.ts` (`applyProjectCommands`) and `src/sync-merge.ts` (`mergeBookStates`) were still in the repository, though only unit tests called them. The app edits and merges books in Swift (`mac/Sources/BookCore`, [ADR 0018](../decisions/0018-native-app-swift-session.md)). What was still used of the two files is now in `src/project-operations.ts`, the form of the operations, and `src/merge-conflicts.ts`, the kinds of conflicts.

Before they were removed, their unit tests ran once more and every call of either one was recorded, with what it answered. The recordings are in `mac/Tests/BookCoreTests/Fixtures/unit-tests`, under the name of the test file, and `UnitTestReplayTests` replays them in Swift without any TypeScript:

- **Edits** (`edits/`, 338 batches): the bytes of both files, the messages, the affected spreads and the references. A refused batch has to have the same code, words and number of the operation, and leave the book untouched. Every batch that changed something is also taken back and repeated (Undo and Redo).
- **Merges** (`merges/`, 144 merges): the files, every conflict with its words and its winner, and the choices of the user.
- **Parts of a merge** (`texts`, `lines`, `sequences`, `ancestors`, `summaries`): Markdown texts, orders of IDs, common ancestors, and the line that names conflicts.

In 30 of the 76 texts Swift deliberately has another result ([Known differences from TypeScript](https://github.com/wirhabenzeit/imageflow/blob/main/mac/README.md#known-differences-from-typescript)). Those cases expect what Swift does, say why, and keep the old answer under `typeScript`.

These cases come on top of the generated ones in `Fixtures/edits` and `Fixtures/merge`, which cover every command on nine books, with malformed commands and long histories of Undo.

| Test file | What it asked of the rules | Now | Left in TypeScript |
| --- | --- | --- | --- |
| `project-commands` | batches, references, scopes, refusals, sources, cover, formats | `edits/project-commands` | removed; what the schema refuses is in `project-operations.test.ts` |
| `kept-commands` | `place_kept`, `discard_kept` | `edits/kept-commands` | removed |
| `photo-set-commands` | the set commands, and box commands on items | `edits/photo-set-commands` | what `inspect_book` reports of sets |
| `list-parameters` | whole lists and single items | `edits/list-parameters` | declarations, values, editors, findings, sample content |
| `strict-ends` | commands at the ends of a book | `edits/strict-ends` | page sequence, layout choices, declaration warnings |
| `single-pages` | commands without facing pages | `edits/single-pages` | formats, geometry, page sequence |
| `page-rendering` | merging a split sheet in a format without facing pages | `edits/page-rendering` | the same case with the page's own layout rules |
| `inspector-model` | every field's address is one `set_parameter` takes | `edits/inspector-model` | the address fits the schema, and leads to the value that the field shows |
| `panel-model` | `writeField` does what `set_parameter` does | `edits/panel-model` | `writeField` against those same recordings |
| `sync-merge` | merges, texts, orders, ancestors, choices | `merges/sync-merge` and the parts of a merge | removed |
| `photo-set-sync` | photo sets edited on two Macs | `merges/photo-set-sync` | removed |
| `sync-revision` | a merged book keeps its revision | `merges/sync-revision-*`, and `testAMergedBookIsReadBackAtItsRevision` | saving, sending and taking in a version, which the viewer's code shares |
| `text-dialect` | a dialect set on one Mac reaches the other | `merges/text-dialect` | references, snapshots |

`photo-sets` also had one case of the merge's own clean-up, which is now `testAPhotoThatAMergeRemovesTakesTheItemsThatHeldIt`.

Not carried over:

- A crop with an infinite zoom, which JSON cannot hold. The schema test has it.
- Merges with a photo of the source kind `online`, which only that test declared. The app has no such kind.
- `declaration lookups reject inherited layouts` is replayed as a layout that does not exist, since a declaration that came as JSON inherits nothing.
- The tests gave cover formats no measures, and an ID generator of their own. The recordings have measures, and IDs from counted bytes; that an ID which is taken is drawn again is `testANewIDThatIsTakenIsDrawnAgain`.
