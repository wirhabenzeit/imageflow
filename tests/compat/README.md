# Compatibility checks

These checks keep books, templates and agents made for ImageFlow 1.0.0 working. Contract 1 and the book format were
frozen at `v1.0.0`, the first public release (ADR 0008, #77): from then on they change only by addition, and these
checks fail when something existing books rely on is removed or changed.

## Compatibility books

`books/` holds one book per built-in starter, made by a script of the Electron app (`scripts/compat-books.mjs` on the branch `maintenance/1.1`) from the starter's
complete sample book: the sample's content (which File › New no longer copies into new books), its own copy of the
template, and that template's hash in `project.json`. They are kept apart from `sample/`, which keeps evolving.

When the script writes them, the photos (copied from `sample/shared/photos/` by `copySample`) and the template files
are byte-identical to the samples', so git stores them only once. They were last written when the template API's names
were fixed for 1.0.0 (`ctx.pageNumbers`, `pageCount`, `min`/`max` in the print output; see
[compatibility](../../docs/template-api/compatibility.md#persistence-and-evolution)): a template with the old names no
longer loads, on purpose, so the books of before could not stay; and written again when the deprecated template
features were removed and the starter's `vendor/LICENSES/` was completed. They were written once more when a format's `maxFileSize` became a number, and a final time from the `v1.0.0` release
commit. They hold Photobook starter 0.16.0, with its cover and page layouts and the sample's recorded route, Wall
calendar 1.5.1 and Typography 0.2.1.

- `mac/Tests/BookCoreTests/BookFormatTests.swift` and `mac/Tests/BookTests/BookSessionTests.swift`: each book reads with the current schema, opens, and is not
  changed by opening.
- `mac/Tests/TemplateCompilerTests/FrozenBundleTests.swift`: each book's own template copy compiles to the bundle that the Electron app made of it, and has the
  hash the Electron app gave it.
- `tests/compat-books.test.ts`: there is a book for every built-in starter.

`expected.json` has what the last Electron release made of each book: its format, page count and trim size, and the warnings that a sample shows on purpose (the
starter's shows two empty example boxes). The desktop smoke suite that rendered and exported the books against it is on the branch `maintenance/1.1`.

If one of these fails, the app no longer opens an existing book the way it did. Fix the app. Recreating the books
hides the break from every book people have already made.

The books were recreated a final time from the `v1.0.0` release commit ([1.0 freeze](../../docs/releasing.md#10-freeze))
and never change again. When a starter changes, these books stay as they are: they stand for the books people made
with 1.0.0.

## Compatibility surface

`api-snapshot.json` records the surfaces existing books, templates and agents depend on. Help text and doc comments are
left out:

- **Book format:** the fields and rules of `project.json` and `photos.json` in book format 8, which the app writes, and in
  formats 1 to 7, which it still reads.
- **Sync format:** the same of the commit and the state in version 3, and in version 2 for books nobody has converted, and
  of the other records in the storage. Both come from `mac/Tests/BookCoreTests/Fixtures/saved-formats.json`, which is made
  of the Swift schemas: a Swift test fails while it is not what they say, and `npm run generate:saved-formats` writes it.
  A rule in code is there by its name, so give it another name when you change what it accepts.
- **Template API:** the `imageflow` runtime exports, `contract1Capabilities`, `capabilities`, and every declaration in
  the shipped `authoring/*.d.ts` files.
- **MCP tools:** each tool's read-only flag and its argument and result schemas.

`npm run compat:report` compares the current code with the snapshot. CI runs it after the unit tests. When something
differs, CI lists what was removed, changed or added in the job summary. A removed or changed entry fails the build;
an addition is reported. When an addition is intended, run `npm run compat:snapshot` and commit the updated
`api-snapshot.json` with it, so the pull request diff shows the API change.

Removed or changed entries are the ones that can break existing books, templates or agents. Added entries are usually
safe extensions. In the book and sync formats some are not, because the books and records there are do not have what the
addition asks for and would no longer be read. In a shape that the snapshot has, these fail the build too:

- a new field that is `refused` when missing;
- a new entry of `rules`, or a further shape in an `allOf`;
- a new restriction of a value, such as `minimum`, `maxLength`, `is`, `keys`, `const`, or an `enum` or a `type` where there
  was none.

These extend the format: a new field that may be missing (`left out`, or with a default), an option of an `enum`, an
alternative at the end of an `anyOf`, a new kind of record, and a new format version, with which `newest` rises. To ask for
more of a book, add a format version and convert to it.

CI runs `npm run compat:report -- --strict`, which exits with an error when an entry was removed or changed or a saved format
refuses more, and only reports other additions. It was switched on with the `v1.0.0` release commit, when the surface was frozen
([1.0 freeze](../../docs/releasing.md#10-freeze)). Plain `npm run compat:report` reports without failing.
