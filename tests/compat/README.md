# Compatibility checks

These checks show when a change affects books, templates or agents that already exist. **Nothing here is frozen yet.**
Contract 1 and the book format stay open until the first public release (ADR 0008, #77). Until then the checks make
changes visible. They don't stop design changes.

## Compatibility books

`books/` holds one book per built-in starter, made by `node scripts/compat-books.mjs --write` from the starter's
complete sample book: the sample's content (which File › New no longer copies into new books), its own copy of the
template, and that template's hash in `project.json`. They are kept apart from `sample/`, which keeps evolving.

When the script writes them, the photos (copied from `sample/shared/photos/` by `copySample`) and the template files
are byte-identical to the samples', so git stores them only once. They were last written when the template API's names
were fixed for 1.0.0 (`ctx.pageNumbers`, `pageCount`, `min`/`max` in the print output; see
[compatibility](../../docs/template-api/compatibility.md#persistence-and-evolution)): a template with the old names no
longer loads, on purpose, so the books of before could not stay; and written again when the deprecated template
features were removed and the starter's `vendor/LICENSES/` was completed. They were written once more when a format's `maxFileSize` became a number. They hold Photobook starter 0.14.2, with its
cover and page layouts and the sample's recorded route, Wall calendar 1.3.1 and Typography 0.2.0.

- `tests/compat-books.test.ts` (unit tests, every CI run): each book opens with the current schema, resolves every
  source, bundles its own template copy with the recorded hash, and is not changed by opening. A book with a newer
  `schemaVersion` is refused with a request to update ImageFlow and left unchanged.
- `scripts/smoke-compat-books.mjs` (desktop smoke suite): each book renders without errors, and without warnings other than those
  `expected.json` records for it (the starter's sample shows two empty example boxes on purpose), keeps the
  format, page count and trim size in `expected.json`, exports a print PDF with one trimmed page per book page, and no
  file changes. It also opens a newer-format book in the app and checks the update message.

If one of these fails, the app no longer opens an existing book the way it did. Fix the app. Recreating the books
hides the break from every book people have already made.

Until the release, recreate the books when a starter changes in a way you want covered, and update `expected.json`
in the same commit. At the release, recreate them a final time from the release commit
([1.0 freeze](../../docs/releasing.md#10-freeze)). From then on they don't change.

## Compatibility surface

`api-snapshot.json` records the surfaces existing books, templates and agents depend on. Help text and doc comments are
left out:

- **Book format:** `schemaVersion` and the JSON Schemas of `project.json` and `photos.json`.
- **Template API:** the `imageflow` runtime exports, `contract1Capabilities`, `capabilities`, and every declaration in
  the shipped `authoring/*.d.ts` files.
- **MCP tools:** each tool's read-only flag and its argument and result schemas.

`npm run compat:report` compares the current code with the snapshot. CI runs it after the unit tests. When something
differs, CI lists what was removed, changed or added as a warning and in the job summary. It never fails the build.
When the change is intended, run `npm run compat:snapshot` and commit the updated `api-snapshot.json` with it, so the
pull request diff shows the API change.

Removed or changed entries are the ones that can break existing books, templates or agents. Added entries are usually
safe extensions.

`npm run compat:report -- --strict` exits with an error when an entry was removed or changed, and still only reports
additions. CI does not use it yet: it is switched on with the 1.0.0 release commit, when the surface is frozen
([1.0 freeze](../../docs/releasing.md#10-freeze)).
