# Where the tests of the TypeScript rules went

Until #873, `src/project-commands.ts` (`applyProjectCommands`) and `src/sync-merge.ts` (`mergeBookStates`) were still in the repository, though only unit tests called them. The app edits and merges books in Swift (`mac/Sources/BookCore`, [ADR 0018](../decisions/0018-native-app-swift-session.md)). What was still used of the two files is now in `src/project-operations.ts`, the form of the operations, and `src/merge-conflicts.ts`, the kinds of conflicts.

Before they were removed, their unit tests ran once more and every call of either one was recorded, with what it answered. The recordings are in `mac/Tests/BookCoreTests/Fixtures/unit-tests`, under the name of the test file, and `UnitTestReplayTests` replays them in Swift without any TypeScript:

- **Edits** (`edits/`, 338 batches in 9 files): the bytes of both files *in book format 8*, the messages, the affected spreads and the references. The recordings are in the formats 1 to 7 that the tests used. The app converts a book when it opens it, so the recorded files are converted as well (`converted(project:)`), and those bytes are compared, not the recorded ones. A refused batch has to have the same code, words and number of the operation, and leave the book untouched. Every batch that changed something is also taken back and repeated (Undo and Redo).
- **Merges** (`merges/`, 144 merges in 8 files): both project files in the format they were recorded in, the content files, and the line that sums up the conflicts. Of each conflict all that a merge says: kind, path, winner, ID, place, label and the words for both sides. A refused merge is compared by its reason up to the first colon, since what follows are the words of the zod schema. Two things may differ in form: the order of what both sides set aside in one spread, and the lines of a header that both changed, if it says the same.
- **Parts of a merge**: 76 Markdown texts (`texts`), with the field, both values and the winner of each conflict, also where a value is `.inf` or `.nan`; and the merge by line (`lines`), orders of IDs (`sequences`), common ancestors (`ancestors`) and the line that names conflicts (`summaries`).

The tests hold the number of cases of each file, so none can go missing unseen.

In 30 of the 76 texts and 3 of the 144 merges Swift deliberately has another result ([Known differences from TypeScript](https://github.com/wirhabenzeit/imageflow/blob/main/mac/README.md#known-differences-from-typescript)). Those cases expect what Swift does, say why, and keep the old answer under `typeScript`. If the two are ever the same again, the replay fails.

The three merges are those of `the choice in a conflict over a placeholder is asked for once, and applied`. Both sides change the fields `created` and `title` of a header with a placeholder:

| Choice | TypeScript | Swift |
| --- | --- | --- |
| none | one conflict for the text, the other Mac's text | a conflict for each field, the same text |
| the ID of the text: this Mac; else the other | this Mac's text | that ID names no conflict, so the other Mac's text |
| the ID of the text: the other Mac; else this one | the other Mac's text | that ID names no conflict, so this Mac's text |

The last two have the opposite winner because they choose under an ID that only TypeScript gave. With the IDs that Swift gives, both have the old text and winner, which a second run of each case holds. `testAChoiceForEachFieldBesideAPlaceholderIsAppliedAndAskedForOnce` tries every way to choose, and `testAChoiceForAWholeTextDecidesNoFieldOfIt` that the sync engine asks again when it gets the old ID, where neither side wins. Of the generated merges in `Fixtures/merge/starter/front-matter.json`, the 12 runs over a header with a placeholder that has conflicts are held in the same way; until then their conflicts were not compared. `testTheReplayTakesNoOtherAnswer` changes the winner, the text, every other part of a conflict and the summary of the three merges, and expects the replay to fail each time.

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

- The format number that a command leaves in `project.json`. The tests asked that a book stays in format 1 or 2 when a command leaves the cover alone and rises to 3 when it changes the cover, that a set on a page is written in format 7, and that the last item of a set takes format 7 with it. The app writes format 8 whatever a book uses, and the replay compares after the conversion, so it would not notice another number in a recording. Which format the contents need is still tested for the viewer's code, as `bookFormatOf` in `tests/book-format.test.ts`, but not after a command.
- A crop with an infinite zoom, which JSON cannot hold. The schema test has it.
- Merges with a photo of the source kind `online`, which only that test declared. The app has no such kind.
- `declaration lookups reject inherited layouts` is replayed as a layout that does not exist, since a declaration that came as JSON inherits nothing.
- The tests gave cover formats no measures, and an ID generator of their own. The recordings have measures, and IDs from counted bytes; that an ID which is taken is drawn again is `testANewIDThatIsTakenIsDrawnAgain`.
