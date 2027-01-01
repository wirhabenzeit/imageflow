# Template API (contract 1)

Status: implemented reference for the v1 runtime. The executable schemas in `src/template.tsx`, `src/parameters.ts`, `src/format.ts`, and `src/project.ts` govern validation. The authoring declarations are in `authoring/imageflow.d.ts`; the complete working example is `sample/starter/template/index.tsx`. Historical proposals are not alternative supported APIs.

This page is generated from the topic files in [`template-api/`](template-api), which the ImageFlow MCP server (`get_authoring_context` with `docs`) and the [agent skill](../skills/imageflow-templates/SKILL.md) serve one at a time. Edit those files and run `npm run generate:docs`.

## Topics

- [Authoring workflow](#authoring-workflow): MCP tools, revisions and drafts.
- [Project commands and preview targets](#project-commands-and-preview-targets): Batch edits, parameter scopes and previews.
- [Package](#package): Imports, examples and contract-1 features.
- [Declaration](#declaration): defineTemplate and layout builders.
- [Page layouts](#page-layouts): Page roots, geometry and facing pages.
- [Parameters](#parameters): p.* types, options and defaults.
- [List parameters](#list-parameters): List items, IDs and edit commands.
- [Boxes and elements](#boxes-and-elements): Photo boxes, Markdown flow, text.meta and composing a text.
- [Print format](#print-format): Trim, bleed, safe areas and pagination.
- [Template library](#template-library): Import, previews and openingSpreads.
- [Switching layouts](#switching-layouts): Content, crops and saved layout state.
- [Layout families](#layout-families): Variant tags, and family pickers: a built-in choice, several choices, or a component with its choices as fallback.
- [Dependencies](#dependencies): npm bundles, licences and allowed sites.
- [Render function](#render-function): render(ctx), caching and photo metadata.
- [Rendered images](#rendered-images): Async artwork for previews and export.
- [SVG maps](#svg-maps): Vector tiles, projection and attribution.
- [Click-to-edit](#click-to-edit): Open parameter controls with ctx.edit().
- [Anchors](#anchors): Cross-references, pages, credits and page titles.
- [Editing UI](#editing-ui): Generated controls and custom editors.
- [Element editors](#element-editors): React controls and parameter scopes.
- [Document editors](#document-editors): Book-wide parameter editors.
- [Editing on the page](#editing-on-the-page): Inline editor placement and styling.
- [File parameters](#file-parameters): p.file, file() and imported assets.
- [Template findings](#template-findings): Report input problems with issue().
- [Geometry helpers](#geometry-helpers): Insets, grids and design coordinates.
- [Platform components](#platform-components): Spread, boxes, Element, Text and Caption.
- [CSS contract](#css-contract): Fonts, CSS variables, language and hyphenation, and print styling.
- [Validation](#validation): Template load and render checks.
- [Stored project data](#stored-project-data): Saved layouts, crops and parameters.
- [Authoring and compatibility details](#authoring-and-compatibility-details): SDK types, enum maps and preview limits.
- [Inline plain text (`inline-text`)](#inline-plain-text-inline-text): Edit strings with ctx.Text, and photo captions with ctx.Caption, on the page.
- [Formatted text (`formatted-text`)](#formatted-text-formatted-text): Inline Markdown and FormattedText.

## Authoring workflow

How an agent edits an ImageFlow book through the MCP server. The template API topics describe what a template can declare; this topic describes the order of work and which tool does what.

### Orientation

1. Call `list_books` to get the handle and input revision of each open book. Several books can be open: pass the handle of the one you mean as `project` in every later call. Its `folder` tells books with the same title apart.
2. Call `get_authoring_context`. It returns the parsed template declarations (`template`), saved and current template identity, the files under `template/`, a table of contents of the API reference (`topics`) and the shipped examples (`examples`). Ask for the topics you need with `docs: ['list-parameters', …]`, for example sources with `includeExamples: ['minimal']`, and for template or Markdown files with `includeSource`. Those calls return just what they ask for, without the declarations again; one for topics or examples alone has no `revision` either.
3. Call `inspect_book` for the saved spreads, sources and parameter values. The `elements` view measures boxes and elements of one spread after whole-book text flow.

### Editing

- Edit `template/` TSX, CSS and assets directly with your workspace tools. The open book shows each edit at once. For a larger change, try it as a draft first (see Verifying).
- Edit registered Markdown at its source location; linked Markdown stays outside the package.
- Edits to Markdown and `template/` files are not Undo steps in ImageFlow, and the book's history records their names, not their contents: only `apply_book_changes` and `import_sources` saves can be undone in the app. A `rename_source` is recorded in the book's history, but is not an Undo step. Before a larger pass over texts or template files, such as a proofreading or translation pass, keep a copy of the files you change (or use the book's git repository, if it has one) and tell the user how to go back.
- Use `apply_book_changes` for sheet/page changes in `project.json` and metadata changes in `photos.json`. See [Project commands and preview targets](#project-commands-and-preview-targets) for examples. Address split-page content with `page: 'left' | 'right'` beside `spread`; unaddressed content commands return `SPREAD_SHOWN_AS_PAGES`.
- While an editor is active, dry runs and draft checks still validate against saved inputs. Saves that change only other spreads go through; a blocked save (one touching the editor's spread or page, or anything book-wide) reports `EDIT_IN_PROGRESS` with the active editor when available. `inspect_book` with `view: "summary"` also shows it.
- Copy new content into `inbox/` and call `import_sources`. Then assign the returned IDs with a command batch.
- Parameter commands use saved scopes: `document`, `spread`, `cover`, `box` or `element`. An element editor can also own spread parameters; use `scope: 'spread'` for those fields, not `scope: 'element'`.
- Mark a single user-written string the page prints with `<ctx.Text presentation="inline">`, so it is typed where it prints ([inline-text](#inline-plain-text-inline-text)). Small text at whole-spread zoom opens the panel instead.
- To find the parameter a request means, read each parameter's description with its unit, range and options. Give new parameters a description when their meaning or direction is not obvious from the label.
- To start or extend a template, read the [package](#package) topic's example table, fetch the closest example with `includeExamples` and copy its layout.
- For an empty book, inspect `template.openingSpreads` and insert suitable layouts with `insert_spread` or facing page pairs with `insert_page_pair`. `openingSpreads` describes new-book defaults and is not applied again automatically.
- Use a layout family when layouts are variants of one design (`template.layoutFamilies`; `family` and `variant` on each layout). Give a family a `choice` picker, which the app draws, or `choices` when its variants differ in more than one tag; a component is for what tags cannot express; pickers choose by variant tags, not hard-coded IDs. Switch variants with `switch_layout` and the layout ID of the variant ([Layout families](#layout-families)).

### Verifying

- A tool result is an error (`isError`) only when the call itself failed, and then has `error: { code, message }` with a SCREAMING_SNAKE `code`, such as `SPREAD_NOT_FOUND` or `REVISION_CONFLICT`. A check that ran and found problems is a successful result: read its `state`, `checks` and `diagnostics`, whose codes are kebab-case, such as `text-overflow`.
- Call `check_book` with a spread preview after every edit. Images include whole-book text flow. Layout errors carry the spread and template source line; text that runs out of its box or overlaps other text is reported per block.
- Set `typescript: true` to type-check template sources against the installed runtime. Type errors do not suppress usable images.
- Preview a new or unused layout before saving it: call `check_book` with `draft.operations` (an `insert_spread` with a `ref`) and target the preview at its `$ref`. Then apply the same operations with `apply_book_changes` to save them. A book whose page count the format does not take yet (one spread added to a book that grows in steps of four pages) gets a `page-sequence` warning that names the pages to fill before export; save it anyway, and fit the page count before export, where it is an error.
- Try changed template files before they are live: put them into a folder in `inbox/`, laid out as inside `template/` (`inbox/draft/index.tsx` for `template/index.tsx`), and call `check_book` with `draft: { template: "inbox/draft" }`. Only the changed and new files go there. Add `operations` to place a new layout in the same draft, `typescript: true` to check its types, or `fixtures` (without `operations`) to stress-test it. The open book stays as it is. When it looks right, move the files into `template/` yourself. New packages and new `network` sites need the live template.
- Use `preview.target.spreads` for a contact sheet of up to 12 spreads, and `box` or `element` targets for close-ups. `guides` and `labels` add trim, safe-area and box outlines.
- Stress-test layouts with `check_book` `fixtures`: synthetic typical, long, empty, portrait-photo, valid-GPX and malformed-file content per format, with a coverage matrix and a bannered fixture contact sheet that is never the saved book. Coverage names the checks that did not run. `params` and `document` test settings at other values than their defaults, such as `{ "photoEdge": "bleed" }`.
- To choose photos, call `inspect_book` with `view: "sources"`, `unplaced: true` or `captured: { from, to }`, and `sheet: {}`: an image of up to 48 photos, uncropped, with their IDs and capture times. Photo records carry the original's `width` and `height` in pixels where they are known.
- To see how sharp placed photos print, call `check_book` with `inspect: { spread }`: each photo box has `print` with the original's `widthPx` and `heightPx` and the `ppi` it prints at, `measured: true` where the render measured it, as `render.photoResolution` counts it, or estimated from the size its source reported for a photo the render has no size for, such as one whose file is unavailable (`ppi: null` without a known size). Compare it after `replace_source`.

### Revisions

`list_books`, `get_authoring_context`, `inspect_book`, `check_book`, `resolve_sync_conflicts` and the write tools (`apply_book_changes`, `import_sources`, `rename_source`) return the input `revision`. A context call for topics or examples alone, `list_book_checkpoints`, `rebuild_dependencies` and the template library tools do not. Pass it as `expectedRevision` to commands, page-number previews and drafts. A `REVISION_CONFLICT` means the book changed: inspect or check again before editing. Its `changed` lists the files that differ from the revision you passed (`project.json`, a text, a template file), where ImageFlow still knows that revision, and its message names the first few. Template files are inputs too, so editing `template/` also changes the revision: after a template edit, take the new `revision` from `check_book` before the next `apply_book_changes`, or it is rejected once. A linked text saved in another app, such as a note someone is typing in Obsidian, changes the `revision` but not the book: a revision from before it is still accepted as `expectedRevision`, except for a page-number preview, and a check it interrupts stands, with `superseded`. When the user saves the book in ImageFlow during a check, or photos change in Lightroom, the result stands for the `revision` it names, and `superseded.revision` is the one to edit next; `get_authoring_context` and `inspect_book` then return the book as it is now, with `checkedRevision` for the diagnostics of the one before. When template files, texts or photo files change, the call is repeated for you until the book is quiet; a `SOURCE_CHANGED` error means it kept changing, and names what changed. A dry run or draft against a revision that has since changed is planned at the current one and says so in `revisionMoved` and `notice`; a commit always needs the revision of the book as it is. Commands need a unique `idempotencyKey`, so a retry of the same request after a lost reply returns the original result instead of applying the batch twice, also after ImageFlow restarts. After reopening a book, `list_book_checkpoints` with the key confirms whether a batch was committed and lists what changed since.

## Project commands and preview targets

Pass these operations to `apply_book_changes` with `project`, `expectedRevision`, a unique `idempotencyKey`, and an Undo `label`. The same operations work in `check_book.draft.operations` with `project` and `expectedRevision`. With `draft.template`, they may use what changed template files declare ([Authoring workflow](#verifying)). A batch holds 1–100 operations in execution order. Use `dryRun: true` to validate without saving.

Use layout, format and parameter IDs from `get_authoring_context`; use spread and source IDs from `inspect_book`. A command that creates a spread can name it with `"ref":"chapter"`. Later commands and draft preview targets refer to it with the string `"$chapter"`. Use an earlier spread ID or reference in `after`, or use `null` to insert at the start. With no `after`, inserts append, before the closing page of a book that has to close on one, and duplicates follow the original.

### Exterior covers

Pass `cover: true` where a layout, box, or element operation would otherwise name a spread. Use `scope: "cover"` for whole-cover parameters. Run these operations as a batch or check them as a draft.

```json
[
  { "op": "switch_layout", "cover": true, "definition": "wrapPhoto" },
  { "op": "set_parameter", "scope": "cover", "key": "title", "value": "Along the coast" },
  { "op": "assign_source", "cover": true, "box": "hero", "kind": "photo", "source": "registered-photo-id" }
]
```

### Layout and book operations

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

Spread and page inserts can supply initial `params`, `boxes` and `elements` by ID. In a page pair, omit a side to leave it blank. See [Page layouts](#page-layouts) and [Switching layouts](#switching-layouts) for compatible placements and saved content.

The result's `affectedSpreads` lists the inserted, removed, moved or changed spreads in book order. The spreads after an insert, removal or move only change page numbers. A change that affects every spread of a book with more than 12, such as another title or book setting, has `affectedSpreadCount` instead of the list. The renumbered ones are counted in `renumbered`, such as `"41 spreads, now pages 5–86"`, and are not listed. A layout that prints other spreads' page numbers, such as a contents page, can change without being listed: check it when `renumbered` is present. A replayed request (same `idempotencyKey`) leaves `renumbered` out.

### Parameter and list operations

Use `scope:"document"` with just a `key`, or `scope:"spread"` with a `spread` and `key`. Use `scope:"cover"` with just a `key` for a parameter of the cover layout. Use `scope:"box"` or `scope:"element"` with the owning box or element ID in `owner`. Add `page:"left"` or `"right"` when addressing a split page. Omit `page` for unsplit units.

| Operation | Example |
| --- | --- |
| Set a parameter | `{"op":"set_parameter","scope":"element","spread":"$pair","page":"left","owner":"map","key":"track","value":"stage-1"}` |
| Remove a saved value, including one whose declaration was removed | `{"op":"reset_parameter","scope":"document","key":"colophon"}` |
| Append a list item | `{"op":"insert_list_item","scope":"document","key":"credits","item":{"id":"guide","name":"Aida"}}` |
| Change fields on a list item | `{"op":"update_list_item","scope":"document","key":"credits","id":"guide","values":{"name":"Aida A."}}` |
| Move a list item to the start | `{"op":"move_list_item","scope":"document","key":"credits","id":"guide","after":null}` |
| Remove a list item | `{"op":"remove_list_item","scope":"document","key":"credits","id":"guide"}` |

See [Parameters](#parameters) and [List parameters](#list-parameters) for value types and list defaults.

### Source, crop and metadata operations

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

### Preview targets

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

## Package

A template is the `template/` folder of a project:

```
template/
  index.tsx        default export: defineTemplate({...})
  styles.css       imported from index.tsx: @font-face rules, Markdown typography, shared rules
  fonts/           static font files (WOFF2, TTF, OTF)
  assets/          optional SVG or raster artwork used by the design
  spreads/         optional: one file per spread definition
```

The app bundles `index.tsx` with esbuild. `react` and `imageflow` are provided by the host and must not be bundled. Relative imports, CSS imports, and asset imports inside `template/` are allowed. Other packages come from npm through the template's saved dependency bundle ([Dependencies](#dependencies)). Templates must render deterministically without fetching data, timers, state, or effects. This is an authoring requirement, not a guarantee that arbitrary template JavaScript is safe; open only projects you trust.

`imageflow` exports `defineTemplate`, `spreadFor`, `p`, `mm`, `pt`, `inch`, `printFormat`, `Spread`, `Page`, `PhotoBox`, `MarkdownBox`, `Element`, `asset`, `file`, `geometry`, `box`, `issue`, `capabilities`, `RenderedImage`, `FormattedText`, `plainText`, `Choice`, `fonts` and `memoize`. A build fails with a hint to update ImageFlow when a template uses an export the installed app does not have.

### Examples

[`docs/examples`](examples) holds complete templates that compile against the installed declarations:

| Example | Shows |
| --- | --- |
| `minimal.tsx` | **Quickstart.** One layout with a full-bleed photo, an editable heading, a book setting and a page number. |
| `page-layouts.tsx` | Reusable `page()` layouts with `<Page>`, `markdown: 'inline'` on-page text (`ctx.Text`) and photo captions (`ctx.Caption`). |
| `photo-story.tsx` | Photo and story, text continuation across layouts, chapter anchors and a contents layout. |
| `grid-bleed.tsx` | A photo grid inside the safe area and a full-bleed panorama with a caption. |
| `generated-element.tsx` | Generated SVG content from element parameters, edited by clicking it. |
| `file-input.tsx` | An optional CSV file input, parsed by the template, with a structured finding for bad lines. |
| `editing-levels.tsx` | Editing UI at three levels: generated controls, arranged `controls` with a condition, and a custom editor using `Control`. |
| `responsive.tsx` | Two formats and one layout that arranges itself by the shape of the chosen format. |
| `layout-family.tsx` | A layout family of three variants (grid size × text box, one combination missing) with a picker component of two independent choices (deprecated; kept as the example of an existing template), and the same choices declared as `choices` for apps that do not run the component. |
| `inline-editor.tsx` | An element editor on the page (`presentation: 'inline'`): a focus ring dragged into place where it prints. |
| `list-parameter.tsx` | A list parameter: timeline stops the user adds, reorders and removes, each with a place, a date and a colour. |
| `photo-frames.tsx` | Photo boxes drawn by render callbacks: SVG shapes that mask the photo. |

Agents receive them with `get_authoring_context` and `includeExamples`. To start a template, copy `minimal.tsx` (or the closest example) and add layouts. To extend one, copy a single layout and its declarations. The starter template is the complete reference book, not a required starting point.

The examples use the generic `serif` and `sans-serif` font families, so they preview anywhere but **PDF export reports them as errors and asks for confirmation**: PDF preflight expects fonts bundled inside `template/` and loaded with `@font-face` from CSS the template imports. Before printing, add font files to `template/fonts/`, import a stylesheet that declares them, and use those families. The starter template shows the pattern ([Fonts and output](#fonts-and-output)).

### Requirements and compatibility

Every supported contract-1 runtime provides the complete baseline below, including document editors, network declarations, rendered images and editing on the page. A template selects it with `contract: 1`; no `requires` list is needed:

```ts
defineTemplate({ id: 'travel', version: '2.0.0', contract: 1, … })
```

| Baseline feature | Provides |
| --- | --- |
| `anchors` | `anchors` declarations and `ctx.book`. |
| `geometry` | The `geometry` helpers. |
| `box-helpers` | `box.photo` and `box.markdown`. |
| `template-issues` | `issue()` structured findings. |
| `typed-components` | `ctx.PhotoBox`, `ctx.MarkdownBox` and `ctx.Element`. |
| `spread-builder` | `spreads` as a function, `spreads: ({ spread }) => ({ … })`. |
| `bound-geometry` | `ctx.geometry` and the `rect` prop of platform components. |
| `text-component` | `ctx.Text`. |
| `format-helper` | `printFormat`. |
| `box-records` | `box.photos`. |
| `editor-controls` | `controls` on spreads, boxes and elements. |
| `editor-native-controls` | `Control` and `importFile` in element editors, and the element's other parameters in the editor dialog. |
| `layout-families` | `layoutFamilies`, `family` and `variant` on layouts, and a family's picker: a built-in choice or a component. |
| `editor-spread-parameters` | `spread` on an element editor: layout parameters edited together with the element's, with `setSpread` and `<Control scope="spread">`. |
| `opening-spreads` | `openingSpreads`, the spreads a new book starts with. |
| `page-layouts` | `page()` declarations, `<Page>`, page-local geometry, side-aware contexts and independent facing pages ([Page layouts](#page-layouts)). |
| `single-pages` | Formats without facing pages (`facingPages: false`) and `span: 'page'` layouts. |
| `editor-context` | `context` in element and document editors: the spread they were opened from, as `render` sees it, kept current. |
| `document-editors` | `editors`: editors of document parameters, opened from nodes marked with them. |
| `editor-network` | Declared HTTPS origins for editors and rendering, subject to user approval. |
| `rendered-images` | `<RenderedImage>` for host-managed asynchronous pictures in preview, check and export. |
| `rendered-vectors` | SVG pictures from `<RenderedImage>` (markup, an `<svg>` element or an `image/svg+xml` Blob) placed in the page as vectors with the template's fonts, and `output="vector" \| "raster"` ([Rendered images](#rendered-images)). |
| `book-credits` | `credits` on layouts and `ctx.book.credits`: what the book uses that needs a credit, collected for a credits page ([Credits](#credits)). |
| `font-coverage` | `fonts`: the bundled faces and the characters they can set, for text the template draws itself ([Fonts and output](#fonts-and-output)). |
| `inline-editors` | `presentation: 'inline'` on element and document editors: editing on the page, in the frame of what the editor was opened from ([Editing on the page](#editing-on-the-page)). |
| `inline-text` | `ctx.Text presentation="inline"` for plain-string typing in template typography, with existing parameter scopes and Undo. |
| `inline-caption` | `ctx.Caption`: a photo box's caption, typed on the page and saved with the photo as Edit Caption… saves it ([Photo captions on the page](#photo-captions-on-the-page-inline-caption)). |
| `list-parameters` | `p.list` of flat items with stable IDs, the generated list control, `Control` for one item's field, and item-level project commands ([List parameters](#list-parameters)). |
| `template-preview` | `preview`: the template's own image for New Book instead of a render of its opening spread ([Template previews](#template-previews)). |
| `photo-render` | `PhotoBox` children: a render callback that draws the box's photo from its crop, such as through an SVG mask ([PhotoBox render callbacks](#photobox-render-callbacks)). |
| `formatted-text` | `markdown: 'inline'` on string parameters: bold, italic and strikethrough, shown by `ctx.Text` and `<FormattedText>` ([Formatted text](#formatted-text-formatted-text)). |
| `app-controls` | `<Choice>`: ImageFlow's own segmented choice for element editors and layout-family pickers ([App controls](#app-controls)). |
| `text-metadata` | `text.meta` on Markdown boxes: the fields of the source's YAML header, the same on every box of the chain ([Text metadata](#text-metadata)); every placed text in `ctx.book.texts` ([Texts](#texts)); and `boxes` in `anchors`. |
| `template-lineage` | `basedOn`: the template a fork was copied from, so a fork can take an ID of its own ([Forks and starter updates](#forks-and-starter-updates)). |
| `book-language` | `language`: the book's language as `lang` on every rendered page; `lang` on platform components; a Markdown text's `lang` header ([Language and hyphenation](#language-and-hyphenation)). |
| `text-paragraphs` | `paragraphs` on `ctx.Text`: one `<p>` per paragraph of a multiline string, spaced by template CSS and typed on the page as paragraphs ([inline-text](#inline-plain-text-inline-text)). |
| `physical-covers` | `coverFormats` and `coverLayouts`: the book's exterior cover as one sheet, sized by the printer's specification ([Exterior covers](#exterior-covers)). |
| `text-composition` | `compositions`: named functions that compose a text from its blocks, adding, replacing or wrapping them; a Markdown box names one with `composition` ([Composing a text](#composing-a-text)). |
| `photo-sets` | `box.photoSet`: a box that holds any number of photos in order, `items` in the render context, `item` on `PhotoBox` and `ctx.Caption`, and `PhotoSetTarget` ([Photo sets](#photo-sets)); book format 7. |
| `page-titles` | `title` on layouts: the name of the page a layout is on, such as a calendar page's month, shown after the page numbers in the spread list, on the canvas and in the Book check in place of `label` ([Page titles](#page-titles)). |
| `facing-page` | `ctx.facing()` on page layouts: the facing page's measured boxes, elements, captions and resolved parameters on a split sheet, plus `geometry.mirror` ([Aligning with the facing page](#aligning-with-the-facing-page)). |
| `cover-text` | Markdown boxes in cover layouts, drawn with `ctx.MarkdownBox`: a text such as a flap text that starts and ends on the cover, assigned and checked as on a page; `cover: true` on its placement in `ctx.book.texts` ([Texts on the cover](#texts-on-the-cover)). |
| `memoize` | `memoize(fn)`: cache a pure calculation with primitive arguments; frozen results, bounded and cleared when the template changes ([Caching expensive calculations](#caching-expensive-calculations)). |
| `layout-family-choices` | `picker.choices` on a layout family: one app-drawn segmented choice per variant tag, for variants told apart by several tags ([Layout families](#layout-families)). Needed in `requires` only when the picker has no `component`: `component` with `choices` loads on every build, since a 1.0 build ignores `choices` beside a component (with a harmless warning, see [Layout families](#layout-families)). |
| `cover-box-bar` | `bar` on a box of a cover layout: the parameters its edit bar shows ([Editing UI](#what-the-edit-bar-shows-bar)). A 1.0 build rejects the key there, so such a template lists it; `bar` anywhere else needs no entry. |
| `picker-components` | A host surface: the app draws a family's `picker.component`, which is deprecated ([Layout families](#layout-families)). A host without it is to draw the family's `choices` instead, or to show one variant when it declares none ([Editing UI](#what-the-template-owns-and-what-the-app-draws)). |
| `panel-editors` | A host surface: the app shows custom element and document editors in its panel, including the panel fallback of `presentation: 'inline'` editors. A host without it is to show the parameters an editor owns as generated controls ([Editing UI](#what-the-template-owns-and-what-the-app-draws)). |


The last two are *host surfaces*: ImageFlow's desktop app has both, and an app shell that cannot run template components in part of its panel lacks one or both. The native Mac app in development lacks `picker-components` and has `panel-editors`, so it refuses a template that lists `picker-components` in `requires`. **A 1.0 build knows neither name** although it draws components and editors, so `requires: ['picker-components']` (or `'panel-editors'`) makes every 1.0 build refuse the template as one for a newer app, and `capabilities.includes('picker-components')` is `false` on a 1.0 build. Declare the fallback and leave surfaces out of `requires`, unless the template cannot work without the surface and 1.0 builds may refuse it. To adapt at run time, treat an absent name on a build that predates the names as unknown, not as a host that lacks the surface: a build that lists `layout-family-choices` knows the surface names, so test `!capabilities.includes('layout-family-choices') || capabilities.includes('panel-editors')`. The fallbacks need no declaration beyond the family's `choices` and the editor parameters' own labels and limits.

Use `requires` for extensions beyond the contract-1 baseline. Unsupported extensions are rejected when the template loads, with an update hint. Listing baseline features in `requires` is also valid.

`capabilities` lists all supported features. `get_authoring_context` reports the contract, `baseline`, the supported capabilities beyond it as `extensions`, and module `exports` in `capabilities.templateApi`. The baseline is defined in `src/runtime-exports.ts`.

An app update never rewrites a project's template folder. Renaming an ID, moving a parameter to another scope or changing an ID's type needs an explicit migration in the template and in `project.json`; ImageFlow never reinterprets or deletes saved values on its own.

## Declaration

The following sketch illustrates the scopes; `MonthGrid` and the abbreviated format are placeholders. Use [`minimal.tsx`](examples/minimal.tsx) for a complete, compilable starting point.

```tsx
import { box, defineTemplate, mm, p, printFormat, Spread } from 'imageflow';
import './styles.css';

export default defineTemplate({
  id: 'senja-starter',
  version: '0.1.0',
  // Shown in the template library and the New Book picker.
  label: 'Senja journal',
  description: 'Full-bleed photos with a field-notes text column.',
  // Optional, for a fork: the template it was copied from, at the version copied (see Template library).
  basedOn: { id: 'imageflow-starter', version: '0.13.1' },
  // Optional: what New Book shows for the template. Without it, a render of the first opening spread.
  preview: './preview.jpg',
  // Optional: the book's language, for hyphenation and :lang() (see CSS contract). Default 'en'.
  language: 'de-CH',
  contract: 1,

  // One print format, or several named `formats` the user chooses between; see below.
  format: printFormat({
    label: 'Square · 30 × 30 cm',
    trim: { width: mm(294), height: mm(294) },
    /* bleed, safe, pageCount, output … */
  }),

  // Document scope: the template controls, read through ctx.document.
  parameters: {
    showPageNumbers: p.boolean({ label: 'Show page numbers', default: true }),
    accent: p.color({ label: 'Accent colour', default: '#2c5070' }),
  },

  // `spread` types each layout's render context from its own declarations and the document parameters above.
  spreads: ({ spread }) => ({
    story: spread({
      label: 'Photo and story',
      parameters: {
        heading: p.string({ label: 'Heading', multiline: true, default: '' }),
        eyebrow: p.string({ label: 'Chapter label', default: '' }),
      },
      boxes: {
        hero: box.photo('Main photograph', { showCaption: p.boolean({ label: 'Show caption', default: true, shows: 'caption' }) }),
        body: box.markdown('Story', { flowOrder: 1 }),
      },
      render: (ctx) => (
        <Spread className="story">
          <ctx.PhotoBox id="hero" rect={ctx.geometry.page('left', 'bleed')} />
          <ctx.Caption box="hero" className="caption" />
          <ctx.Text parameter="eyebrow" className="eyebrow" />
          <ctx.Text parameter="heading" as="h1" className="heading" style={{ color: ctx.document.accent }} />
          <ctx.MarkdownBox id="body" className="body editorial" />
        </Spread>
      ),
    }),

    calendar: spread({
      label: 'Calendar month',
      parameters: {
        year: p.integer({ label: 'Year', default: 2027 }),
        month: p.integer({ label: 'Month', min: 1, max: 12, default: 1 }),
      },
      boxes: { photo: box.photo('Photo of the month') },
      elements: { grid: { label: 'Calendar grid', parameters: { firstWeekday: p.enum({ label: 'Week starts', options: ['monday', 'sunday'], default: 'monday' }) } } },
      render: (ctx) => (
        <Spread className="calendar">
          <ctx.PhotoBox id="photo" className="left-page bleed" />
          <ctx.Element id="grid" className="grid">
            <MonthGrid year={ctx.params.year} month={ctx.params.month} firstWeekday={ctx.elements.grid.params.firstWeekday} />
          </ctx.Element>
        </Spread>
      ),
    }),
  }),
});
```

### Declaring layouts

`spreads` holds all interior layouts of the template — both full-spread layouts and single-page layouts. Declare it as a function of `{ spread, page }`: use `spread()` for a full spread and `page()` for a reusable single page (see [Page layouts](#page-layouts)). Stored project data and MCP commands refer to a layout's key in `spreads` as `definition`. The `spread` and `page` builders type each layout's `ctx.params`, `ctx.boxes`, `ctx.elements` and edit paths from the layout's own declarations, and `ctx.document` from the template's `parameters`, so the document settings are declared once. `defineTemplate` calls the function and validates the resulting record; the builders themselves only exist for TypeScript and return the declaration (`page()` also sets `span: 'page'`).

`spreads` can also be a plain record. Its spreads are then typed only broadly (`UntypedRenderContext`), unless they come from `spreadFor(documentParameters)`, which returns the same builder for spreads declared outside `defineTemplate`, such as in their own files. Pass it the same object as the template's `parameters`: a spread typed with document parameters the template does not declare, or declares with values the spread could not accept (a number for a string, an enum with more options), fails type checking, whether `spreads` is a record or a function that returns it, and the Book check warns about it (`declaration-document-mismatch`), because `ctx.document` would lack those values at runtime.

The authoring types reject declaration mistakes that used to load silently:

- A template needs exactly one of `format` or `formats`; `defaultFormat` must name one of the `formats`.
- Unknown properties, such as `paramters` for `parameters`, `lable` or `mutliline` in a parameter, or `flowOrdr` in a box, fail type checking, usually with a "did you mean" hint. This covers spreads, their box and element declarations, and parameters (checked against the parameter's `type`), whether they come from the `spread` builder and `p.*`/`box.*` helpers or are written as plain objects. Values TypeScript only sees as a wider type, such as a declaration built by a function returning `BoxDeclaration`, are checked at runtime only.

At runtime, for templates that are not type-checked, an unknown property anywhere in the declaration (template, format, spread, box, element, element editor or parameter) is reported as a `declaration-unknown-property` warning that names the property, its path and the property it probably meant. It is a warning rather than an error so that contract-1 templates that loaded before keep loading. When an unknown property makes the declaration invalid, for example `lable` leaving `label` missing, the declaration error lists it next to the schema error.

The print output fields that were renamed before 1.0.0 are the exception: a format or cover format that still declares `minimumTextSize`, `maximumFileSize`, or `minimum` or `maximum` in `resolution`, fails to load, with an error that names the old field and the new one ([renames](#persistence-and-evolution)). Ignored, the book would lose a check or a limit without notice. The same holds for the declarations removed before 1.0.0, `output.fonts` in a format or cover format, `output.maxFileSize` as an object (`{ pages, cover }`) and `span: 'left'` or `span: 'right'` on a layout: the load fails with an error that names what replaces them.

### Reusable declarations and typed IDs

Declarations are plain objects, so share them as constants. `box.photo(label, parameters?)` and `box.markdown(label, { flowOrder?, parameters? })` declare boxes without repeating `type`. `box.photos(ids, label, parameters?)` declares several photo boxes with explicit IDs, typed without casts: `boxes: box.photos(['one', 'two', 'three'], (id, i) => 'Photo ' + (i + 1))`. The ID stays where the box is declared, which keeps its saved identity explicit:

```tsx
const caption = p.boolean({ label: 'Show caption', default: false });
const story = box.markdown('Story', { flowOrder: 1 });
spread({ label: 'Story', boxes: { hero: box.photo('Main photo', { caption }), story }, render: (ctx) => … })
```

With the `spread` builder, the render context types every parameter, box and element of its layout. `ctx.PhotoBox`, `ctx.MarkdownBox` and `ctx.Element` are the platform components restricted to that layout's IDs, so `<ctx.PhotoBox id="heor" />` fails type checking. The top-level components accept any ID for extracted helpers. `MarkdownBox` takes `columns` as a number or a numeric string, so an enum value such as `'2'` needs no cast. Runtime validation still checks every rendered box and element, for code that is not type-checked.

## Page layouts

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

### Declaring and rendering a page

A page layout's `label` names its tile in the sidebar, which shows about 10 characters at a usual width; see [Layout families](#layout-families) for naming short labels. `page()` sets `span: 'page'` and types the layout's parameters, boxes, elements, edit paths and document parameters like `spread()`. Page and spread layouts share the `spreads` record, so every layout ID must be unique. A page can declare the same parameters, controls, boxes, elements, anchors, credits, family and variant tags as a spread. Optional `sides: ['left']` or `sides: ['right']` restricts a facing page's placement; omit it to allow both sides.

Page coordinates start at that page's left trim edge. `ctx.geometry.page(area?)` returns its trim, safe or bleed rectangle; `ctx.geometry.design(canvas).page(x, y, width, height)` scales a design into those local coordinates. `ctx.geometry.spread()` and requests for the facing page's geometry throw. In a `page()` layout `ctx.geometry.spread()` is also a type error. `ctx.geometry.page('right')` is not, since the same layout may be on the right: on the left page it throws. Leave the side out, and the area is that of the page being drawn. Use `ctx.side` (`'left'`, `'right'`, or `'page'` without facing pages) to mirror artwork when needed. `<Page>` exposes the same value as `data-side` and supplies the side's outside/binding safe and bleed variables.

`ctx.pageNumbers` contains only this page's number: `{ left }`, `{ right }`, or `{ number }` without facing pages. A page reads only its own parameters, boxes and elements directly, and can inspect the facing page's measured layout on a split sheet through `ctx.facing()`. The whole-book index remains available through `ctx.book`; anchors and credits declared by a page belong to that page, regardless of a declaration's `side`. Text flow visits the left page first, then the right, using each page's own `flowOrder`. Identical box IDs on the two pages are independent boxes.

### Aligning with the facing page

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

### A page in the other colour theme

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

### Choosing pages in the editor

Click either half of a sheet to select that side. The Inspector shows **Left page** or **Right page** once a spread is split, with that page's settings and content. Left/right arrows move through pages; thumbnails, reorder, duplicate and delete still operate on whole sheets.

The layout browser shows all designs in one grid: two double-page designs or four single-page designs fit across, with equal gaps. A patterned blank-page tile sits in the same grid. Choosing a page design splits a full spread: the selected side gets the chosen design, and the facing side restores its remembered page or starts blank. With a whole sheet selected, the target is the left page. Dragging a layout onto a half uses the drop position. Page designs keep the same positions when the selected side changes. Designs with a side restriction remain visible but disabled on the other side. A page preview shows one page; assistive descriptions explain content moves and replacements without hover tooltips.

Choosing a spread layout merges the two pages into one layout. **Blank page** clears the selected full-sheet side's layout while keeping its stored content. **Book → Swap Pages** exchanges the complete page states; it is enabled only when each layout permits the opposite side. Each action is one Undo step. When both page layouts declare a setting with the same key and the same choices, the Inspector says under it where the facing page has another value, and its context menu has **Apply to Both Pages**; labels and defaults may differ. See [Switching layouts](#switching-layouts) for content transfer rules.

Opening and closing units in a `single-pages` format use ordinary page layouts that allow the required side, without creating a split sheet. A template with only page designs can start a facing book and add sheets: a full sheet begins with a design on an allowed side and a blank facing page. The platform blank-page choice is currently offered for full-sheet positions.

### Testing and automation

The editor supports page selection, page settings and source assignment, cropping, inline text and element editors, layout changes, content recovery, Undo, saving/reopening and PDF export. To test a reusable design, place it on both sides, edit just one page, switch or merge layouts, Undo, save/reopen, and export. Test each allowed side in every offered format; synthetic layout fixtures also render page designs on their allowed sides.

MCP content commands accept `page: 'left' | 'right'` beside the sheet's `spread` ID for split sheets. This applies to parameters (including list items), source assignments, crops, clearing boxes and each endpoint of `swap_content`. `scope: 'spread'` means the selected page's layout parameters when `page` is present. Omit `page` for document parameters, book ends and non-facing units. Unaddressed content commands on split sheets return `SPREAD_SHOWN_AS_PAGES`; page addressing on an unsplit unit is rejected.

Use `switch_layout` with `page` to split a full facing sheet or change its selected side, or choose a spread layout to merge it. The selected side wins when merging. `clear_page` shows a blank side while retaining content for recovery; `swap_pages` exchanges page states if their side restrictions allow it. `insert_page_pair` inserts a sheet with `pages.left` and/or `pages.right`, each with a `definition`, optional `params`, `boxes` and `elements`; a side that is omitted, or an empty object, is blank, and both may be: `{"left":{},"right":{}}`. It supports `after` and `ref` like `insert_spread`. Whole-sheet duplicate, move and remove commands also work on split sheets. All commands retain the normal revision checks, atomic batches, drafts and shared Undo.

`inspect_book(view: 'parameters')` returns `pageDeclarations.left/right` for a split sheet (null for a blank page), beside its saved `pages` values. It does not label hidden spread declarations as visible. Element inspection accepts `page`; whole-sheet inspection includes each measured node's page. Detail previews use `{ spread, page, box }` or `{ spread, page, element }`, so identical IDs on facing pages stay separate. Whole-page preview targets still use `{ spread, side }`, or a physical `{ page: number }` with `expectedRevision`.

## Parameters

`p.*` helpers create plain, serializable schema objects; the editor generates controls from them, and the `spread` builder infers render-context types from them. A spread declared as a plain object gets a broad context.

| Helper | Value | Options |
| --- | --- | --- |
| `p.boolean` | `boolean` | `default`, `shows` (on a photo box: `'caption'`, see below) |
| `p.integer` | `number` | `default`, `min`, `max`, `step`, `unit` (display only) |
| `p.number` | `number` | `default`, `min`, `max`, `step`, `unit` (display only) |
| `p.string` | `string` | `default`, `multiline`, `maxLength`, `placeholder`, `markdown` ([Formatted text](#formatted-text-formatted-text)) |
| `p.enum` | one of `options` | `default`, `options` (an array of values or a value-to-label map), optional `labels` for arrays |
| `p.color` | `#rrggbb` | `default` |
| `p.date` | ISO date `YYYY-MM-DD` | `default`, `min`, `max`, `precision` (`day` or `month`) |
| `p.file` | file ID, or `''` when none is assigned | `accept` (lowercase extensions such as `'.gpx'`); see File parameters |
| `p.list` | array of items, each `{ id, ...fields }` | `item` (the fields), `min`, `max`, `default` (items, `[]` when omitted); see List parameters |

Every parameter has a `label` and a `default` (`p.file` supplies `''`, `p.list` `[]`); a saved value outside the constraints is reported and replaced by the default for rendering, but kept in `project.json`.

Any parameter, at any scope, may also have a `description`: plain help text of up to 1000 characters (trimmed, not empty), for people and agents alike. Say what the value means, which way it goes and when to change it, so an agent asked to "zoom the map out a bit" knows which parameter to lower:

```ts
zoom: p.number({ label: 'Zoom', default: 1, min: 1, max: 8, step: .1,
  description: 'Higher values zoom in. 1 shows the whole route; 2 shows half its width.' }),
```

A yes/no parameter of a photo box that prints the photo's caption says so with `shows: 'caption'`:

```ts
hero: box.photo('Main photograph', { showCaption: p.boolean({ label: 'Show caption', default: false, shows: 'caption' }) }),
```

Print the caption with `<ctx.Caption box="hero" />`: it shows only while this parameter is on, and clicking it types the caption on the page ([Photo captions on the page](#photo-captions-on-the-page-inline-caption)). Any placed photo's caption can also be edited from the page (**Caption…** beside the box's settings, **Edit Caption…** in its context menu). With `shows`, entering the first caption of a photo also switches the parameter on, as a caption would otherwise be saved and not printed. Changing a caption, or removing it, leaves the parameter alone. `shows` has no effect elsewhere, and ImageFlow 1.0.0-beta.24 and earlier ignore it.

Once any photo box of a template, on a spread or the cover, declares `shows: 'caption'`, ImageFlow takes the template at its word: **Caption…** appears in the photo toolbar only on boxes with such a parameter or that render `ctx.Caption`, as a caption typed at a box that never prints it would look like a failed edit. **Edit Caption…** stays on every placed photo, since the caption belongs to the photo and may print elsewhere; at a box without the parameter its field says "This layout doesn't print captions." A template that never declares `shows` offers **Caption…** on every placed photo, as ImageFlow cannot tell which boxes print one. ImageFlow 1.0.0-beta.25 and earlier offer it everywhere.

Descriptions appear with the parameter's type, range, `step`, `unit` and options in `get_authoring_context` (under `template`) and in `inspect_book`'s parameter view. In the editor, a field shows its parameter's description only as its hover tooltip, so the settings stay uncluttered; write it for agents first. A `description` on a `controls` entry is shown under the field instead and replaces it there; control descriptions have the same limits. Descriptions never change defaults, allowed values or saved data. Put units in `unit`, not in the description.

Scopes: `parameters` at template level (document), on a spread definition (spread instance), on a box or element (element instance). Values are stored in `project.json` at the matching scope. There is no inheritance between scopes.

#### One setting for many layouts

A setting that many layouts share is a constant that each of them spreads into its `parameters`. There is no declaration that adds a parameter to every layout: each layout says what it has, and its `render` has to use it.

```ts
const photoEdge = p.enum({ label: 'Photo edge', default: 'bleed', options: { bleed: 'To the edge', margin: 'With a margin' } });
const shared = { photoEdge };

photo: page({ label: 'Photo', parameters: { ...shared }, /* … */ }),
story: page({ label: 'Story', parameters: { ...shared, heading: p.string({ label: 'Heading', default: '' }) }, /* … */ }),
```

Keep the key and the choices the same everywhere: the value then stays when the user switches between these layouts, and **Apply to Both Pages** in the Inspector is offered on a sheet with two of them. Where the whole book should have one value, declare it once in the template's `parameters` instead and read `ctx.document`. For a book value with exceptions, give the layouts a choice such as `book`, and fall back to `ctx.document` for it.

## List parameters

A list holds a variable number of flat items, such as the GPX tracks of one map, each with its own colour and label:

```tsx
const mapParameters = {
  tracks: p.list({
    label: 'Tracks',
    item: {
      track: p.file({ label: 'GPX track', accept: ['.gpx'] }),
      colour: p.color({ label: 'Colour', default: '#c0392b' }),
      label: p.string({ label: 'Label', default: '' }),
    },
    min: 0, max: 12,
  }),
};
// render: ctx.elements.map.params.tracks is { id: string; track: string; colour: string; label: string }[]
```

- **Items are flat.** `item` declares the fields with the other `p.*` helpers: file, string, number, integer, colour, date, enum and boolean. There are no nested lists. `id` is not a field name: it is the item's own ID.
- **Saved value:** a JSON array in `project.json`. Each item has a stable `id`, generated by the app when the user adds or duplicates an item, so reordering, Undo and editor drafts address the item, not its position. Use it as the React `key`. A missing field takes its default.
- **Default:** `[]`, or `default` items valid against `item`. `p.list` gives default items without an `id` one from their position (`item1`, `item2`, …), skipping IDs other default items already use.
- **Validation:** each item is checked with the field's own rules, and `min`/`max` bound the count. In `render`, a field with a value it does not allow takes its default, an item without a unique valid `id` is left out, and a count outside `min`/`max` (or a value that is not a list) uses the list's default. Each problem is reported per item; the saved data is never rewritten. A list's file fields are checked like file parameters: a missing or unreadable file is a Book check error naming the item.
- **Generated control:** a compact list with add, remove, duplicate and reordering (drag, or the arrows), where each row shows a one-line summary (the file name, the first text, a colour swatch) and opens to the item's fields on click. Every change is one Undo step. In the inline editor's toolbar the list is a *Tracks (3)* button that opens it in a popover, so the toolbar stays one row. `controls` can name the list like any parameter.
- **Custom editors** receive and `set` the whole array; ImageFlow validates it like any other value, so items need their `id`. `<Control parameter="tracks" />` renders the generated list control, and `<Control parameter="tracks" itemId={track.id} field="track" />` renders one field of one item, such as an import per track. `itemId` and `field` go together and only lists take them; the types check `field` against the item fields. An `itemId` the list never had is an error; once the item is removed, the control renders nothing.
- **Agents** set the whole array with `set_parameter`, or change one item with `insert_list_item`, `update_list_item`, `remove_list_item` and `move_list_item`, addressed by its `id` (docs/mcp.md).
- `ctx.Text`, `ctx.edit` conditions and `controls` `when` cannot compare a list; show its items with your own markup.

The starter's Map layout draws every track of its `tracks` list; *Fit tracks* frames all of them. It replaces the map's earlier single `track` and `trackColor`; books saved with those are not migrated (no released books use them).

## Boxes and elements

- `boxes` declares content boxes. `type: 'photo'` accepts a photo from the photo index; `type: 'markdown'` accepts a Markdown file; `type: 'photoSet'` holds any number of photos in order ([Photo sets](#photo-sets)). Boxes may declare their own `parameters`.
- Markdown boxes on a spread need a unique `flowOrder` when the spread has more than one. Continuation follows project spread order, then `flowOrder`.
- `elements` declares generated artwork (calendar, ornaments with options) that has parameters but no assigned content.
- Identifiers are stable keys: renaming one is a breaking change for projects using the template.

### Photo sets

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
- **Item keys.** ImageFlow gives each item a key of its own, the set's ID, a hyphen and eight random letters or digits, such as `days-k3f9a2bq`. The key is the item's identity: its crops, focus and parameters stay with it when the items are reordered, and commands address it by its key (`move_set_item`, `set_crop`; see [Project commands](#project-commands-and-preview-targets)). Never derive meaning from a key or its order; read the order from `items`.
- **Per-item parameters.** `parameters` on a set are declared once and set per item: `item.params.caption` is this item's value. Their edit paths name the item's key, `` ctx.edit(`boxes.${item.id}.caption`) `` and `` <ctx.Text parameter={`boxes.${item.id}.caption`} /> ``; `PhotoBox` marks an item's parameters itself, as it marks a box's.
- **What throws.** `PhotoBox` or `Caption` with a set's ID and no `item`, with an `item` the set does not show (an item beyond `max`, or a key of another set), or with `item` on a photo box; and `PhotoSetTarget` with an ID that is not a set of the layout. Each fails the spread's render with a message that names the component and the ID.
- **Same ID, same type.** A set ID is a box ID: in every layout that declares it, it is a photo set, and layouts that declare it share its items ([Switching layouts](#switching-layouts)). `min`, `max`, the label and the parameters' constraints may differ between them.
- **Spreads and pages only.** A cover layout that declares a photo set fails to load: declare photo boxes on the cover.
- **Saved data.** A book that uses a set is saved in book format 7: `sets` holds each set's item keys in order, and `boxes` each item's box state ([Stored project data](#photo-sets)). A set without items has no entry, so a template that declares sets changes nothing for books that never fill one.

### Text metadata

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
- **Values.** `meta` holds what JSON can: strings, numbers, booleans, `null`, lists and objects. YAML 1.2's core schema applies, so `2024-05-01` and `no` stay strings. A source without a header has `meta: {}`. ImageFlow does not check the fields, except `lang` (below): read the keys your layout understands, check their shape, and fall back to the layout's normal rendering otherwise. Report a field you cannot use with [`issue()`](#template-findings).
- **One source, every box.** `meta` is read from the saved file before any spread renders and is the same object for every box of the chain, whatever the flow puts in it, so a layout may size or style its boxes from it. Two sources on a spread each keep their own `meta`; the layout decides which one, if any, styles the page around them. Other pages read it through [`ctx.book.texts`](#texts), and `anchors` through `boxes`. In layout previews a Markdown box has no flow position, so its `text` is `null` there.
- **Common fields.** The app reads two fields to name a text: `title` heads its tile in the Texts tab and names it in menus, the Inspector and the Book check, unless the text starts with a heading, and `date` (`2026-11-03`) tells days apart in menus. Use them for those meanings, so the texts of a book, written in ImageFlow or in an app such as Obsidian, behave the same in every template: the starter shows `title` above a story and marks the `places` (`[{ name, latitude, longitude }, …]`) on its inset map.
- **Language.** One field is ImageFlow's own: `lang`, a BCP 47 tag such as `lang: fr`, sets the language of the text in every box it flows through, over the box's own `lang` and the template's `language`, so hyphenation follows it ([Language and hyphenation](#language-and-hyphenation)). A value that is not a language tag is a `text-lang-invalid` warning on the text's first box, and the text keeps the box's language. It stays in `meta` like any other field.
- **Unreadable headers.** A header whose YAML cannot be read is a `text-frontmatter-invalid` warning on the text's first box. The header is still left out of the text, and `meta` is `{}`.
- **Editing.** ImageFlow does not change the header. Edit it in the Markdown editor or the linked file.

### Composing a text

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

### One box over several rectangles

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

## Print format

`format` is a single `PrintFormat` as sketched in `spikes/pdf-format/print-format-sketch.md` (PR #2): trim, bleed per edge, safe insets, structure (`delivery: 'pages' | 'spreads'`, `ends: 'single-pages' | 'inside-covers'`, page-count rule), and output constraints (container, colour space, transparency policy, resolution range, raster size, font rules, minimum text size). The platform resolves it into concrete geometry once.

A template declares either one `format` or several named `formats`, which the user chooses between under **the template’s settings → Format**:

```tsx
formats: {
  square: bookFormat('Square · 29 × 29 cm', 290, 290),
  landscape: bookFormat('Landscape · 32 × 24 cm', 320, 240),
},
defaultFormat: 'square',   // optional; otherwise the first format
```

`printFormat({ label, trim, bleed, safe, pageCount, delivery?, ends?, output? })` builds a complete `PrintFormat` with less repetition. `bleed` and `safe` take one length for all four sides (`mm(12)`), `{ all, …sides }` where named sides override `all` (`{ all: mm(3), binding: mm(0) }`), or all four sides. `delivery` defaults to `'pages'`, `ends` to `'single-pages'` (to `'inside-covers'` when `delivery` is `'spreads'`, since a PDF of whole spreads cannot open on a single page), and `output` to `{ container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' }`, with given fields replacing those. The result is an ordinary `PrintFormat`. `get_authoring_context` reports every preset in full under `template.printFormats` (by format ID, `default` for a single `format`), next to the active `template.format`, its `formatId` and the `formats` labels. It describes geometry, not a printer's product: page counts, resolution, minimum text size, font rules and file-size limits come from the printer's specification.

`output` says what the printer's PDF must be. Only `container`, `colorSpace` and `transparency` are required, and `printFormat` fills those in; a check whose field is left out does not run.

| Field | Value | What it does |
| --- | --- | --- |
| `container` | `'pdf'` | The file format. PDF is the only one. |
| `colorSpace` | `'sRGB'` | The colour space of the PDF. sRGB is the only one. |
| `transparency` | `'allow'` or `'forbid'` | With `'forbid'`, export reports every page whose PDF uses transparency. |
| `resolution` | `{ min, target, max }` in ppi, with `min` ≤ `target` ≤ `max` | A placed photo below `min` at its printed size is an error (`photo-resolution-low`), and the crop toolbar marks it low, or fair below `target`. `<RenderedImage>` pictures are drawn at `target` for export (300 when left out). Export loads photos no larger than `max` needs (300 when left out). |
| `minTextSize` | A length, such as `pt(7)` | The Book check warns about smaller text (`text-too-small`), except in nodes marked `decorative`. |
| `maxFileSize` | bytes | Export reports a larger PDF (`pdf-file-size`). A format's limit is for the content PDF, a cover format's for the cover PDF. |

A cover format's `output` has the same fields. Photos on the cover are checked and loaded by the cover's `resolution`.

Each entry is a complete `PrintFormat`, so presets may differ in bleed, safe area, page-count rules and output limits, not only in trim. Every format is validated when the template loads (schema and geometry: PDF edges between 10 and 1000 mm, binding bleed within the facing page, safe insets leaving room inside the trim), so a broken preset is a template error rather than something a book discovers after switching to it. The choice is stored as `format` in `project.json` and applies to the whole book. A project without it uses `defaultFormat`, else the first format. A project naming a format the template no longer has is previewed in the default format, but the Book check reports an error, so export asks for confirmation until a format is chosen again. A template with a single `format` ignores the project's choice.

Changing the format re-renders the book: assignments, crops and text sources stay, while text flow, photo resolution and print checks are recomputed. Layouts adapt through `ctx.format` (resolved millimetres), `ctx.geometry` (the geometry helpers for that format), `ctx.formatId` (the chosen key, or `'default'` for a single `format`), and the `--trim-*`, `--bleed-*` and `--safe-*` CSS variables of `<Spread>`. The starter template draws its layouts on a 290 × 290 design page and scales positions with the trim size; full-bleed boxes use the bleed variables directly.

Arbitrary dimensions within declared limits, rather than named presets, are not supported yet.

### Exterior covers

Declare `coverFormats` keyed by interior format ID, and `coverLayouts`. Covers are included in the contract-1 baseline as `physical-covers`; no `requires` entry is needed. For a template with a single `format`, use the key `default`. A cover layout is available for every declared cover format unless its `formats` list names specific IDs. An interior format without a corresponding cover specification opens in the usual content editor.

Each cover layout renders one full exterior sheet. It can declare photo boxes, Markdown boxes ([Texts on the cover](#texts-on-the-cover)), parameters, and elements with generated controls. The render context provides `cover.sheet`, `cover.trim`, and `cover.regions` for the back, spine, front and optional flaps, in millimetres. Use `cover.safe` for text placement. A region can have a `null` safe area if its insets consume the available space. `cover.sheet` starts at negative trim-relative coordinates so artwork can extend into the wrap or bleed.

Otherwise a cover layout reads what a spread layout reads (`CoverRenderContext`): `params`, `document`, `boxes` and `elements`, `edit`, `Text`, `Caption`, `PhotoBox`, `MarkdownBox` and `Element`, `mode` and `view`, and `book`, the whole book as every spread sees it. A cover can name the book's page count on the spine (`ctx.book.pageCount`, or `ctx.interiorPageCount` for the count its spine is sized for), show the first photo of the book (`ctx.book.spreads`), or read an anchor's page. `format` is the interior format the cover wraps, so the cover can match the pages' type sizes. Only what places a spread among the pages is missing: `pageNumbers`, `side` and `spread`, and `geometry` has only `inset`, `grid` and `css`, since the cover's own sheet is `cover`.

The editor shows the cover as the book's first sheet, above the first spread, in the canvas and the thumbnails. It is selected and edited as a spread is: its boxes and elements are clicked to edit, `presentation="inline"` text is typed on the cover, photos are cropped and dropped on it, Markdown files are dropped on its Markdown boxes, an element with an `editor` opens it over the cover, a node marked with document parameters a document editor owns opens that editor, and the Inspector's layout picker previews the cover in each of its layouts. Element editors opened from the cover get the cover's context: `context.pageNumbers` is empty and `context.spread` is `'.cover'`. Export exports the selected sheet's PDF, and the menu beside it the other one. Switching a cover's layout keeps its content by box, element and parameter ID. The Book check runs the spreads' checks on it too: undeclared or missing boxes, template `issue()` findings, photo resolution, sources, fonts, text size and safe areas (fold avoidance counts as outside them), and text that overflows or overlaps.

#### Texts on the cover

A dust jacket's flap text, a blurb on the back or a colophon on the back flap belong to the book's content: authors write them where they write the rest of the book. Declare them as Markdown boxes of the cover layout and draw them with `ctx.MarkdownBox`, as on a page. Included in the contract-1 baseline as `cover-text`; no `requires` entry is needed.

```tsx
coverLayouts: {
  jacket: {
    label: 'Jacket',
    boxes: {
      hero: box.photo('Wrap photo'),
      frontFlap: box.markdown('Front flap text', { composition: 'flap' }),
    },
    render: (ctx) => {
      const flap = ctx.cover.safe.frontFlap;
      return <>
        <ctx.PhotoBox id="hero" rect={ctx.cover.sheet} />
        {flap && <ctx.MarkdownBox id="frontFlap" rect={flap} className="flap-text" />}
      </>;
    },
  },
},
```

- **It starts and ends there.** A cover text never continues on a page, and no text continues onto the cover, so a cover box has no `flowOrder`. Text that does not fit is a `text-overflow` error on the cover, which asks to shorten the text or enlarge the box.
- **Assigned as on a page.** The user drops a file from the Texts tab or Finder on the box, linked or copied, and uses Replace and Remove in the Inspector; agents use `assign_source` and `clear_box` with `cover: true`. The text keeps its dialect, and an edit to a linked file shows on the cover.
- **Rendered as on a page.** `composition` names one of the template's [`compositions`](#composing-a-text), which receive `document`, so a two-language edition picks its section on the cover with the same code as inside the book. The header's fields (`ctx.boxes.frontFlap.text.meta`), `lang` and hyphenation work as in a page's box; `text.part` and `text.partCount` are both 1.
- **The same text inside the book too.** A text may be on the cover and on a page: each shows it from the start, and the flow inside the book is unchanged. [`ctx.book.texts`](#texts) lists the cover box with `cover: true` after the boxes inside the book.
- **Formats without flaps.** Every declared box must be drawn, on the cover as on a spread. Give a jacket's flap texts a layout of their own, limited with `formats` to the cover formats with flaps; switching to a layout without the box keeps its text with the cover, as switching a spread's layout does.

Print specifications can use fixed widths or inclusive page-count bands for the spine and both flaps. Bands cover every valid interior page count, with printer rounding applied in the source unit. Interior page counts include blank pages. Guides and provisional sizing appear in the editor and preview metadata.

#### Printer presets

The Photobook starter has measured presets in `print-presets.ts`: `whiteWallGallerySquare({ paper })` for WhiteWall Gallery Square (Fuji Crystal Archive, Fedrigoni gloss and Sappi silk-matt papers) and `blurbLargeSquare({ paper, cover })` for Blurb Large Square (six papers, `'imageWrap'` or `'dustJacket'`). Each returns `{ format, coverFormat, researched, sources }`. The interior format and the cover come together because the cover's panels, height and spine bands depend on the interior trim and page-count rule. To use a preset, copy `print-presets.ts` into your template folder. It is part of the template, so a book keeps the values it was made with when the app updates.

```tsx
import { blurbLargeSquare, whiteWallGallerySquare } from './print-presets';

const whiteWall = whiteWallGallerySquare({ paper: 'fujiCrystalArchive' });
const blurb = blurbLargeSquare({ paper: 'premiumMatte', cover: 'dustJacket' });

export default defineTemplate({
  // …
  formats: {
    whiteWall: { ...whiteWall.format, label: 'WhiteWall · 29 × 29 cm' },
    blurb: blurb.format,
  },
  coverFormats: { whiteWall: whiteWall.coverFormat, blurb: blurb.coverFormat },
  coverLayouts: { /* … */ },
});
```

A preset is plain data. Spread it to change a field, for example `{ ...blurb.coverFormat, foldAvoidance: { back: pt(18), front: pt(18) } }`. The values were measured from the printers' calculators, templates and help pages on the `researched` date. They were not tested with the printers' uploaders, so check them against `sources` before ordering. If a printer changes its specification, add the new values beside the old ones instead of editing them, so existing books keep their size.

#### A custom cover

For any other printer, write the `CoverFormat` yourself, from the printer's cover template or calculator. This one is for a 21 × 21 cm hardcover with a 5 mm spine up to 40 pages and 7 mm up to 80, with 15 mm wrapped around the board on each edge:

```tsx
const edges = (length: Length) => ({ top: length, right: length, bottom: length, left: length });

formats: {
  square: printFormat({ label: 'Square · 21 × 21 cm', trim: { width: mm(210), height: mm(210) },
    bleed: { all: mm(3), binding: mm(0) }, safe: mm(5), pageCount: { min: 24, max: 80, step: 2 } }),
},
coverFormats: {
  square: {
    kind: 'wrap',
    height: mm(216), panels: { back: mm(213), front: mm(213) },   // the cover board, front and back
    widths: { kind: 'page-bands', bands: [
      { from: 24, to: 40, value: { spine: mm(5) } },
      { from: 42, to: 80, value: { spine: mm(7) } },
    ] },
    outer: { kind: 'wrap', insets: edges(mm(15)) },                // 'bleed' for a jacket or a softcover
    safe: { back: edges(mm(8)), front: edges(mm(8)), spine: edges(mm(1)) },
    foldAvoidance: { back: mm(8), front: mm(8) },                  // a warning band next to the spine
    output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' },
  },
},
```

The bands must cover every page count the interior allows, here 24 to 80 in steps of two. A dust jacket adds `flaps: { back, front }` to each band's `value` and declares `flaps: { safe: { back, front } }` on the cover. Use `widths: { kind: 'fixed', value: { spine } }` when the spine does not depend on the page count.

### Formats without facing pages

Wall calendars, cards, loose print series and posters have no facing pages. Declare them with `facingPages: false`, and every unit of the book is one page: the editor, the thumbnails, the Book check and export works page by page instead of spread by spread. The name follows print convention (InDesign's *Facing Pages* setting).

```tsx
format: printFormat({
  label: 'Wall calendar · A4 portrait',
  trim: { width: mm(210), height: mm(297) },
  facingPages: false,
  bleed: mm(3),                                   // or { all: mm(3), left: mm(5) }
  safe: { top: mm(8), bottom: mm(8), left: mm(8), right: mm(8) },
  pageCount: { min: 13, max: 13, step: 1 },
}),
```

In `PrintFormat` the flag is `structure.facingPages`, and the format's schema depends on it:

| | `facingPages: true` (default) | `facingPages: false` |
|---|---|---|
| `bleed`, `safe` sides | `top`, `bottom`, `outside`, `binding` | `top`, `bottom`, `left`, `right` |
| `delivery` | `'pages'` or `'spreads'` | not allowed: always one page per PDF page |
| `ends` | `'single-pages'` or `'inside-covers'` | not allowed |
| `pageCount.step` | `2` or `4` | `1`, `2` or `4` |

The `all` shorthand of `bleed` and `safe` works in both. A side name of the other kind is a schema error with a hint. Geometry is validated the same way: without facing pages, the PDF page is the trim plus the left and right bleed wide, and the safe insets must leave space inside the trim.

Layouts for these formats use `span: 'page'` (see [Spread spans](#spread-spans)). In a format without facing pages, `ctx.format` and `ctx.geometry` describe one page: `ctx.format.facingPages` is `false`, `bleed` and `safe` have `left` and `right`, `spreadWidth` is the page width, `ctx.geometry.page(area?)` takes no side and `ctx.geometry.spread()` throws. `ctx.pageNumbers` is `{ number }`, anchors report `side: 'page'`, and `ctx.book.pageCount` counts pages as usual. `<Spread>` sets `--bleed-left`, `--bleed-right`, `--safe-left` and `--safe-right` instead of the outside and binding variables. The export has one PDF page per unit, with bleed on all four sides and a TrimBox inset by the bleed on each edge.

The Wall calendar starter, `sample/calendar/template/index.tsx`, is a complete example: two landscape formats without facing pages, a cover and a month layout, months numbered by `month` anchors (`ctx.book.anchors('month')`), and type sizes scaled with the trim width.

### Spread spans

`span` says which pages a layout occupies, and so which formats it fits:

| `span` | Fits | Pages |
|---|---|---|
| `'spread'` | formats with facing pages | two facing pages |
| `'page'` | any format, subject to `sides` | one page; one half of a facing sheet, a single book end, or a non-facing unit |

`span` defaults to `'page'` when no format of the template has facing pages, and to `'spread'` otherwise, so a calendar template does not repeat it on every layout. A layout whose `span` fits none of the template's formats loads with a `declaration-span-unused` warning.

Page designs use `page()` and `<Page>` with page-local coordinates, with optional `sides` restrictions. See [Page layouts](#page-layouts). `span: 'left'` and `span: 'right'`, the end-page layouts of the betas drawn in spread coordinates, were removed before 1.0.0: a template that declares one fails to load, with an error that names `page()` and `sides` ([removed features](#persistence-and-evolution)).

### Book ends

The template and the format each have one job. The template offers layouts with a `span`: a page layout allowing the right side for the opening, a page layout allowing the left side for the closing, and spread layouts or two composed page layouts in between. The format states what the printer expects, and export follows the format alone. `ends` is therefore a requirement, not a permission:

| `ends` | First spread | Last spread | In between |
|---|---|---|---|
| `'single-pages'` (e.g. Blurb) | a page layout allowing right | a page layout allowing left | full sheets: one spread layout or two page layouts |
| `'inside-covers'` (e.g. Saal) | full spread; left half printed on the inside cover | full spread; right half printed on the inside cover | full spreads |

- **Page sequence.** A book that breaks the rule gets a `page-sequence` finding naming the first or last spread, with the kind of layout to switch it to. While the book is edited, checked or saved (in the app and with MCP), it is a warning: a growing book often breaks the rule for a while, and nothing refuses a save because of it. PDF export and the proof report it as an error; PDF export asks for confirmation before saving. A book of only its opening page is reported as missing its closing page. The cover follows the interior: while it is edited and checked, an interior that does not fit yet is a warning on the cover (`cover-page-count`, `cover-page-sequence`), and cover export is blocked until it fits.
- **`delivery` and `ends`.** Single end pages need page delivery: `delivery: 'spreads'` with `ends: 'single-pages'` is a schema error, because a PDF of whole spreads cannot open on a single right page. `printFormat` defaults `ends` to `'inside-covers'` when `delivery` is `'spreads'`, else to `'single-pages'`. A page layout is a whole unit only at a single book end; in a format with `ends: 'inside-covers'` it is used on one side of a sheet shown as pages.
- **Editor.** With `'single-pages'`, nothing is inserted before the opening page or after the closing page, spreads do not move into or out of the end positions, and the end pages are not duplicated. The layout picker at the first and last positions offers page layouts allowed on that side. An empty book starts with a layout allowed on the right. Removing an end spread stays possible and is reported by the page sequence. MCP supports page-addressed edits and `insert_page_pair` (see [Page layouts](#page-layouts)); whole-sheet commands `insert_spread`, `duplicate_spread` and `move_spread` follow the same rules and fail with `INVALID_POSITION`; `switch_layout` fails with `INCOMPATIBLE_LAYOUT` naming the kind of layout the position requires.
- **Declaration check.** A template with a `'single-pages'` format but no page layout allowed on the right or no page layout allowed on the left loads with a `declaration-ends-missing` warning.
- **Opening spreads** may be only the start of a book, so full spreads may come first or last among them; single pages must still be at their own end.

A template may offer formats of both kinds side by side. The layout picker, new spreads and fixtures use only the layouts that fit the chosen format. A format change never restructures saved sheets. A split sheet in a format without facing pages remains split and reports a `layout-format-mismatch` error; choose a page layout to merge it into one unit, or switch back. A book that switches to a format its layouts do not fit still previews (a page layout is drawn on a spread, a spread layout on one page), but the Book check, `check_book` and export report a `layout-format-mismatch` error ("Layouts don’t fit the format") naming each such spread or page, until its layouts are switched. Unlike a page count or book ends that a growing book has not reached yet, a layout of the wrong kind or side is an error everywhere, also on the cover; a page layout that allows only the other side at a book end is one too. The picker of a mismatched spread offers the layouts that fit the new format. Switching back to the earlier format restores the book; assignments, crops and text sources are kept, as with any format change. Opening spreads are checked against the formats of the default format's kind, because a new book starts in the default format.

## Template library

New books are made from the templates in the library: the built-in starter and the templates imported with **Window → Templates → Import…**. Import loads the template like a book would and refuses one that fails to load. Before a template that bundles npm packages or declares `network` sites enters the library, the import lists the packages with their versions and licences and the sites its editors connect to, and **Window → Templates** keeps showing them ([Dependencies](#dependencies), [Element editors](#element-editors)). The library keeps one entry per `id`, compared by `version` as dot-separated numbers: a newer version replaces the entry, while an older version, or the same version with other files, asks first. So bump `version` when you change a template you have shared. `label` (up to 80 characters) and `description` (up to 300) are what the library shows; without a label it shows the ID. A book copies its template when it is created, and `project.json` records the source's hash as `template.hash`; the library is never read while a book renders.

With iCloud sync set up, imported entries and their updates and removals sync between the user's Macs. The synced archive contains authored source, fonts, assets and `vendor/`, like an ordinary export; validation caches, SDK snapshots and rendered previews are derived again on each Mac. Network trust is per Mac and never travels with a template. Built-ins ship with the app, and a book's own template copy is unaffected by library sync.

### Forks and starter updates

A book's template is its own copy. An app update never changes it, even when the library holds a newer version of the template it came from; `project.json` records that template's `id`, `version` and `hash` as provenance, and nothing updates them later. So once you change a book's template, it is a fork.

Give a fork an `id` of its own and start its `version` again, and name the template it was copied from, at the version copied, as `basedOn: { id: 'imageflow-starter', version: '0.11.1' }`. A book made from that template opens with the fork, because its ID check also accepts `basedOn.id`, and a fork saved to the library is a separate entry beside the original. Agents see `basedOn` in `templateIdentity`, so they can tell a fork from an unchanged copy, and an older `version` of the same ID from a newer template. Included in the contract-1 baseline (`template-lineage`).

To bring changes from a newer starter into a fork, compare the two rather than replacing the fork's `template/` folder, which would discard its changes. The starter's `CHANGELOG.md` lists what each version changed. Agents read a library template's files with `read_library_template`, and with `project` it lists which files differ from the book's `template/`. Port what you want by hand, check the book, and raise `basedOn.version` to the version you compared with.

### Template previews

New Book and **Templates** show a picture of each template. By default it is a render of the first opening spread (or, when that is blank, an illustrated sample spread), made once per version and saved: built-in templates ship theirs with the app, and an imported template is rendered when it is imported and kept with it in the library. Both are tied to the [template hash](#template-library), so any change to the template's files makes a new one, and removing the template removes its render. A template that declares `network` sites is saved only once those sites are allowed, so the picture never lacks a map; until then it is rendered again in each session.

When the opening spread doesn't sell the template well, set `preview` to an image inside the template folder, such as `preview: './preview.jpg'`. New Book shows it instead of the render, cropped to fill a tile with the shape of the default format's trimmed page, never letterboxed. **Templates** keeps showing the render in its details, so you can compare. The image must be PNG, JPEG or WebP with a matching extension, at most 2 MB (about 1200 pixels on the long edge is plenty), and inside the template folder: no `..`, no dot folders, no symbolic links. It is part of the template's files and hash, so a book copies it and an export includes it. When the file is missing, too large or cannot be read, New Book falls back to the render. The Book check, and `check_book` and `get_authoring_context` for agents, report a `template-preview-invalid` warning for such a file and a `template-preview-aspect` warning when its width-to-height ratio differs from the default format's page by more than 5%. Update the image when you change the layouts it shows. The wall calendar sample uses `preview` to show a month page instead of its cover. Included in the contract-1 baseline.

To share a template, export it as an `.imageflow-template` file: **Export…** in **Window → Templates** saves a library entry, built-in ones included. To share an edited book template, import its template folder into the library first; an agent can save it with the `save_template_to_library` tool. The file is a zip of the template's files, leaving out dotfiles and `node_modules/`, and exporting the same files always gives the same bytes. Importing it, from **Import Templates…** or by opening it in Finder, gives the same hash as the folder it came from. A zip made with Finder's **Compress** works too, when it holds the template folder or its contents. Files with paths outside the template, links, encrypted entries or damaged data are refused before anything is written.

### Opening spreads

`openingSpreads` lists the units a new book starts with, in order. Creating a book from a library template applies these defaults; the editor also offers them in an empty book. An entry either names one layout with optional layout parameters, or supplies independent page states for a full facing sheet:

```ts
defineTemplate({
  …,
  spreads: ({ spread, page }) => ({
    title: page({ label: 'Title', sides: ['right'], … }),
    photo: page({ label: 'Photo', … }),
    story: page({ label: 'Story', parameters: { heading }, … }),
    panorama: spread({ label: 'Panorama', … }),
    closing: page({ label: 'Closing', sides: ['left'], … }),
  }),
  openingSpreads: [
    { layout: 'title' },
    { pages: { left: { layout: 'photo' }, right: { layout: 'story', params: { heading: 'Day one' } } } },
    { layout: 'panorama' },
    { layout: 'closing' },
  ],
});
```

- A `{ layout, params? }` entry creates one ordinary layout state: a spread, a single end page, or a unit without facing pages, according to the layout and format. A `{ pages }` entry creates a sheet shown as independent pages, with page parameters stored separately. It is available only for facing formats and full-sheet positions.
- Each `pages.left`/`pages.right` state can name a page layout and its own `params`. Omit a side, or use `{}` for that side, to leave it blank. Layout IDs must name page designs, and side restrictions must allow their placement.
- The template fails to load if an entry names an undeclared layout, sets a parameter the layout does not have, or sets a value the parameter does not allow. Parameter checks are per page for a page pair. TypeScript also checks declared layout IDs.
- Single opening and closing pages use ordinary page layouts allowed on the required side. They are not page pairs.
- The opening sequence need not meet the format's page-count rule; books can be built up from it. Validation checks its layouts and page composition against the formats of the default format's kind.
- Without `openingSpreads`, a new book starts with no spreads. An empty book offers every layout that can start it, including reusable page designs. In a facing full-sheet position, a page design starts on an allowed side with the other side blank. The Book check reports `book-empty` until a unit is added.

The starter includes ordinary opening and closing pages and composed photo/story pages in its new-book defaults. Only the Panorama, Chapter opener and full-spread Map are spread templates; contents, inset maps, picture lists and the other designs are independent page templates. Template files are copied into each new book; changing the built-in starter never rewrites an existing book's template.

## Switching layouts

The editor can switch a full sheet between one spread layout and two page layouts without changing its pagination. Choosing a page layout applies to the selected side, and choosing a spread layout merges both pages. Ordinary opening and closing pages stay single units. See [Page layouts](#page-layouts) for the editor controls and current automation limits.

Within a spread or page state, switching layouts keeps the ID-based state below. A sheet also remembers its spread state and each page state independently.

**An ID is the identity.** A box, element or parameter ID means the same thing in every layout that declares it, within its scope: spread parameters, the boxes of a spread and each box's parameters, the elements of a spread and each element's parameters. Each spread or page state keeps values keyed by these IDs; its layout decides which are shown. The same box ID on two facing page states names two independent assignments. Templates need no extra declarations, roles or migration code for this.

- **Same ID, same type.** A box ID has the same box type (photo, Markdown or photo set) in every layout, and a parameter ID has the same parameter type in every layout within its scope. A template that breaks this fails to load with an error naming both layouts. Labels, defaults and constraints (`min`/`max`, `step`, `maxLength`, `multiline`, enum `options`, date `precision`, file `accept`) may differ, so a layout can offer fewer columns or a shorter title than another.
- **Different meaning, different ID.** Reusing an ID shares its value. A closing page would declare `closingLine` rather than `heading`, because a closing line is not the spread heading. Differently named boxes are never matched automatically, and box order plays no part: a two-photo layout shows the boxes whose IDs it declares.
- **Content.** Photo and Markdown assignments show in every layout with a box of that ID. Content a layout has no box for stays in its spread or page state, is listed in the Inspector under *Set aside*, and shows again in any layout that has the box. Switching never deletes content, and sources stay in the project.
- **Placing kept content.** *Place in…* (or dragging the item onto a box of the same spread) moves kept content into a box of the current layout. If the box shows something, the two swap, so that content is kept instead of lost. A move is not a copy: the item is no longer kept, so it cannot appear twice when you switch back. Its crop focus moves with it; its per-layout crops were made for the old box's frames and do not. Box parameters belong to the box ID and stay. Agents do the same with `place_kept`. Dragging a kept item onto another spread, or a source from the strip onto any box, places another use of the source instead. *Discard* (`discard_kept`) removes kept content from the spread; the source stays in the project, and Undo brings it back. Element settings kept for other layouts are listed by element name.
- **Latest edit wins.** There is one value per ID, so an edit made in any layout is what every later layout sees. Replacing a photo in one layout replaces it for all of them; an older assignment cannot come back by switching. Removing a photo or text is a real edit; visiting a layout without that box is not.
- **Parameters.** Spread, box and element parameter values follow the same rule. A value the current layout does not declare stays stored and returns with a layout that does. Values are stored only once set, so a layout whose parameter was never set shows its own default.
- **Rejected values.** When a stored value fails the target layout's constraints (for example a 120-character title where the layout allows 60, or a column count it does not offer), the value is kept unchanged, the layout uses its default, the switch says so, and the Book check warns. Setting the field in that layout replaces the value.
- **Crops.** A crop belongs to the layout it was set in, because frames differ. Returning to a layout restores its crop. A layout without its own crop fills its frame around the centre of the crop set last (the *focus*), clamped to the frame. Assigning another photo to a box starts over: no crop of the previous photo applies to it. Resetting a crop, or setting a centred fill, clears the focus.
- **Photo sets.** A [photo set](#photo-sets) ID is an identity like a box ID: every layout that declares the set shows the same items, in the same order, each with its own crops and parameters. A layout without the set keeps the items stored and lists the set under *Set aside* as one entry, with its label and count, which returns with any layout that declares the set; *Discard* removes all its items. Sets are never matched to photo boxes, and photo boxes never to sets, whatever their IDs or labels: a layout with a pool of photo boxes and a layout with a set share nothing. A layout with a lower `max` shows the first `max` items and keeps the rest, with a `photo-set-over-max` warning, so switching back to the larger layout shows them all again.
- **Text flow.** Continuation is recomputed for the whole book after a switch, from the Markdown boxes each spread now shows.
- **Element editors.** Custom element editors never store their own state; their parameters follow the rules above.

### Between spreads and pages

A layout change reads only the layouts it replaces. Changing one page never takes content from, or changes, the page that stays visible. Splitting replaces the spread layout; merging replaces both shown page layouts.

For each ID the new layout declares, the value comes from:

1. A replaced layout that shows the ID, **including an empty box or a default parameter**. When merging, a stored value beats an empty/default; between two values the selected side wins, or the left side without a selection. A value moves to only one target; when splitting, the chosen side takes first.
2. The target state's own memory, when the replaced layouts did not show that ID.
3. For a page, the spread's stored memory that no shown layout uses.

Moving a box transfers its complete state: assignment, box parameters, focus and per-layout crops. It leaves its source state. Content the target stored for that ID moves to **Replaced**, with its original location, rather than silently returning on a later switch. Parameter values are overwritten like ordinary edits. Cleared boxes and reset/default parameters carry over as empty/default, so an older stored value cannot reappear by switching.

A photo set moves as a whole, with all its items, and replaces nothing. Merging two pages that both hold items of a set concatenates them: the selected page's items first, then the other's, or the left page's first without a selection. Splitting gives the set to the chosen side; when that page remembers items of the same set from an earlier layout, the moved items come first and the remembered ones follow, so nothing goes to **Replaced**. An item whose key the target already holds gets a new key on the way.

Dragging a photo on the page follows the same identities. An item dragged onto another item of its set changes places with it in the set's order; each keeps its crops and parameters. An item dragged onto a filled photo box, or onto an item of another set, swaps photos with it, as two photo boxes do. An item dragged onto an empty photo box moves there with its focus and orientation, and leaves the set. A photo dragged from a box onto a set, on one of its items or on its target, joins the set as a new item and leaves the box, while the set has room.

Content no target takes stays stored where it was. **Set aside** lists it by location: on the spread, on the left page or on the right page. **Replaced** lists overwritten content separately. **Place in…** explicitly returns either kind of content to a compatible shown box, including the facing page; an occupied destination swaps its assignment back. **Discard** removes that item, and Undo restores it.

For example, splitting a spread whose `hero` holds photo A into a left photo page moves A to the left. The right is blank until a layout is chosen or its remembered page returns. Giving the right a text layout never changes the left photo. Merging two pages with different `hero` photos uses the selected page's photo, while preserving the other content for later. Every change is one Undo step, restoring all stored states and replaced content exactly.

Selecting a layout is one edit: Undo restores the previous layout with everything it showed. Pointing at a layout in the picker shows what switching would do, for example *2 photos carried over · 2 photos kept outside this layout · text will reflow*. A selected photo or open edit popover on the spread closes when its layout changes, and an open element editor reports that its values changed, so nothing is saved into a layout it was not opened for.

State that no layout of the template declares (after the template drops a box, element or parameter) stays in `project.json` and is reported in the Book check rather than removed.

## Layout families

Layouts that are variants of one design, such as a photo grid in 2×2 and 3×3, can form a **layout family**. Every variant is still an ordinary layout with its own ID and a fixed set of boxes, so everything in [Switching layouts](#switching-layouts) applies unchanged: choosing a variant is a layout switch, with the same carried, kept and restored content, per-layout crops, rejected-value fallbacks and one Undo step. Families change only how the choice is presented.

```tsx
defineTemplate({
  …,
  layoutFamilies: {
    grid: { label: 'Photo grid', picker: { label: 'Grid size', choice: { tag: 'size', options: { '2x2': '2 × 2', '3x3': '3 × 3' } } } },
  },
  spreads: ({ spread }) => ({
    grid: spread({ label: 'Photo grid 2×2', family: 'grid', variant: { size: '2x2' }, boxes: box.photos(['a', 'b', 'c', 'd'], …), render: … }),
    grid9: spread({ label: 'Photo grid 3×3', family: 'grid', variant: { size: '3x3' }, boxes: box.photos(['a', 'b', 'e', 'c', 'd', 'f', 'g', 'h', 'i'], …), render: … }),
  }),
});
```

- **Declaring:** `layoutFamilies` declares each family by ID with a `label` and an optional `picker`. A layout joins one with `family`. `variant` holds free-form tags (strings, numbers or booleans) that tell the variants apart; ImageFlow gives them no meaning and passes them to the picker.
- **Rules, checked when the template loads:** the family is declared (TypeScript also rejects an unknown family); a family has at least two variants; its variants have the same `span` and `sides` restrictions; tags are on every variant of a family or on none, and no two variants have the same tags; a layout with tags belongs to a family.
- **Box IDs carry the content.** Choose the variants' box IDs so shared content lands where it belongs. The starter's 3×3 grid declares the 2×2 grid's four boxes in its upper-left cells, so growing the grid keeps those photos in place, and shrinking it keeps the other five outside the layout until the spread returns to 3×3.
- **Sidebar:** a family with a picker is one layout preview, named after the family and showing the spread's current variant (or the first one). Clicking it selects that layout, like any other preview. While the spread uses the family, its controls appear first in the spread's or page's settings, below the complete layout browser. A family without a picker shows a preview per variant, next to each other. Keep labels short: at a usual sidebar width, a page tile shows about 10 characters of its name and a spread tile about 22 before cutting it off with an ellipsis (the full name shows on hover). Put the distinguishing word first, so two cut-off names still differ: "Map chapter" and "Text chapter", not "Chapter · map" and "Chapter · text".
- **A choice picker** (`picker.choice`) is the usual picker: ImageFlow's own segmented choice, drawn by the app at once, with one option per variant. `tag` names the variant tag that tells the variants apart, and `options` names each of its values, in the order shown: `{ tag: 'size', options: { '2x2': '2 × 2', '3x3': '3 × 3' } }`. When the template loads, every variant must have the tag, with a value of its own that `options` names, and every option must belong to a variant. It needs no component, no imports and no template code at run time.
- **Choices picker** (`picker.choices`) is the same app-drawn control for variants that differ in several tags, such as a size and a style: an array of axes `{ tag, label, options }`, one segmented choice per axis, shown in this order under its `label`. Choosing an option picks the variant that has that value of the axis's tag and keeps the other axes' current values. Where no variant has the combination, the one that has the chosen value and agrees with most of the other axes is chosen (the first declared on a tie), so give every combination its own variant when you can. When the template loads, every variant must have every axis's tag with a value that axis names, every option must belong to a variant, and no two variants may have the same values on all axes. A template whose picker is `choices` without a component lists `'layout-family-choices'` in `requires`: an app without it asks to be updated, where it would otherwise only say that the picker needs a choice or a component.
- **A component picker** (`picker.component`) is **deprecated**: declare `choice` for one tag or `choices` for several, and write no component in new templates. Template React components draw on the page (an editor with `presentation: 'inline'`); the controls in the app's panel are predefined and drawn by the app. The desktop app still draws the component of an existing template. The native Mac app, which is to replace it, never runs one: it draws the family's `choices`, or shows one variant when the picker declares none. What a component could do and `choices` cannot is to disable an option where no variant has the combination, or to set several tags with one control; with `choices` the app chooses the nearest variant instead (previous point), so give every combination its own variant where you can. The rest of this point and the next three describe the component for templates that still have one. The component runs in a sandboxed frame with the template's CSS, as a labelled settings field. Prefer compact controls, such as a segmented choice for two grid sizes, over preview illustrations; build them from [`<Choice>`](#app-controls) so they match the settings around them. Each `choose(id)` immediately switches layouts as one Undo step; `commit()` applies the current choice and `cancel()` leaves the controls. Undo reverts an applied choice. It receives `variants` (each with `id`, `label` and its `variant` tags), `current` (the variant chosen in the draft), `saved` (the spread's layout), `choose(id)`, `find(tags)` (the first variant whose tags include all the given ones, or `undefined`), `document`, `format`, `readOnly`, `commit()` and `cancel()`.
- **The axes replace the component.** A template that still has a component declares the same choices as `choices` beside it, so that an app that does not run the component shows every variant; a later version may then drop the component. Controls in the app's panel are declared by the template and drawn by the app; a template React component there runs only where the host provides it (the `picker-components` capability, which the desktop app has). A picker has at most one of `choice` and `choices`. A `component` may stand alone or go with `choices`, never with `choice`. With both, the desktop app draws the component, unchanged. A host that cannot run template components draws the axes instead. The desktop app does so when it runs without template frames (a test switch, `IMAGEFLOW_NO_TEMPLATE_FRAMES=1`, which removes `picker-components` and `panel-editors` from `capabilities`), and also when the component's frame fails: the error line stays and the family's axes are drawn below it. A component-only picker has no axes, so it shows the error line alone (and nothing at all without template frames). Declare the axes whenever you write a component: a family with a component alone would show such a host one variant. Loading such a template reports it as `declaration-picker-component-only` in the Book check, and a host without picker components is to report `declaration-host-picker` in its place, naming the family. Write `component` with `choices`, even for one tag (`choices: [{ tag, label, options }]`). The pair of `component` and `choice` is rejected when the template loads, with an error that says to use `choices`: ImageFlow 1.0 requires exactly one of `choice` and `component`, so a template with both would fail to load there. A 1.0 build ignores `choices` beside a component and draws the component, so the template needs no entry in `requires` (`choices` alone, with no component, needs `'layout-family-choices'`). That build shows the warning `declaration-unknown-property`, "ImageFlow does not know property choices and ignores it", and suggests renaming `choices` to `choice`. The warning is harmless; do not follow the suggestion, which would make the template fail to load there. The axes are checked as without a component, so they must name every variant. A component such as the grid picker that disables an impossible combination keeps doing so in the desktop app; the axes are what other hosts are to draw, and they pick the closest variant for such a combination ([`layout-family.tsx`](examples/layout-family.tsx)). Do not list `'picker-components'` in `requires` unless the template cannot work without it and 1.0 builds may refuse it: 1.0 has no such name, so every 1.0 build refuses a template that lists it, although it draws components, and `capabilities.includes('picker-components')` is `false` there. To adapt at run time, treat an absent name on a build that predates the names as unknown: a build that lists `layout-family-choices` knows the surface names, so test `!capabilities.includes('layout-family-choices') || capabilities.includes('picker-components')`.
- **Only declared variants:** a component's `choose` with anything other than a variant ID of the family changes nothing and the inline picker reports the invalid choice. A picker with several independent choices decides itself what a combination without a variant does, for example by disabling that option or choosing the nearest variant: `find({ size: '3x3', text: true }) ?? find({ size: '3x3' })`. Prefer tags over hard-coded IDs, so a new variant needs only a new layout.
- **Changes from elsewhere:** a component picker keeps its frame and measured height while their saved layout and document context follow the book. While the book reloads or cannot be edited, the controls are disabled; messages from stale declarations cannot change the book.
- **Agents and commands** switch layout variants by ID with `switch_layout`; include `page: 'left' | 'right'` for a page family on a split sheet. To check a picker without the app, `check_book` draws it as the desktop app does (the component when there is one) with `preview.target: { spread, picker: true }`, and `choose` clicks one of its controls by label and reports the variant chosen (see the MCP reference). `get_authoring_context` reports `layoutFamilies`, and `family` and `variant` on each layout, so agents see the same grouping.
- **Page families:** page designs can form families too. The picker shows the selected page's variant and changes only that page. Families contain only spread layouts or only page layouts; every page variant allows the same sides.
- **Scope today:** a finite list of explicitly declared variants, controlled from the sidebar's spread settings. The set of boxes is never derived from parameters, and unbounded counts (rows 1 to n) are not supported.

### App controls

`<Choice>` (from `imageflow`) is ImageFlow's own segmented choice: the same control, colours, sizes, selected, disabled and focus states, in light and dark, as the generated settings beside it. Use it in custom element or document editors (and in a deprecated component picker of a layout family) instead of styling buttons yourself; the app's own class names are internal and may change. It is a radio group: Tab reaches the selected option, and the arrow keys, Home and End choose another. Where its options do not fit in one row, it is drawn as a menu instead. `label` names it, shown above the choice unless `hideLabel` (a picker's single choice is already named by the picker's `label`). Options take `{ value, label, disabled? }` with string, number or boolean values. In an element editor, `<Control parameter>` already draws a parameter's control; `Choice` is for choices that are not one parameter, such as variants.

A component picker (deprecated, see [Layout families](#layout-families)) with two independent choices, each disabled where no variant has the combination:

```tsx
function StagePicker({ variants, current, choose, find, readOnly }: LayoutPickerProps) {
  const { kind = 'cycling', photos = 1 } = variants.find(({ id }) => id === current)?.variant ?? {};
  const option = (label: string, tags: VariantTags) => ({ label, value: tags.kind ?? tags.photos, disabled: !find({ kind, photos, ...tags }) });
  return <>
    <Choice label="Stage type" value={kind} disabled={readOnly}
      options={[option('Cycling', { kind: 'cycling' }), option('Stay', { kind: 'stay' })]}
      onChange={(value) => choose(find({ kind: value, photos })!)} />
    <Choice label="Facing photos" value={photos} disabled={readOnly}
      options={[option('Full-page photo', { photos: 1 }), option('Two photos', { photos: 2 })]}
      onChange={(value) => choose(find({ kind, photos: value })!)} />
  </>;
}
```

## Dependencies

A template can use npm packages, such as a map or chart library (included in the contract-1 baseline):

1. Add the package to `dependencies` in `template/package.json` (create it if needed). Do not run `npm install` in `template/`.
2. Import the package as usual: `import maplibregl from 'maplibre-gl'`, and its CSS with `import 'maplibre-gl/dist/maplibre-gl.css'`.
3. Rebuild: an agent calls the `rebuild_dependencies` tool; in the app, choose **Book → Template → Rebuild Template Dependencies**. ImageFlow installs the packages with the npm on your Mac (install Node.js if you have none) into its own cache outside the book, keyed by `package.json` and `package-lock.json` so an unchanged set is reused at once, and writes npm's updated `package-lock.json` back. Install scripts do not run, and `file:` dependencies, such as a package in `template/packages/`, install from the same folders. Since no build step runs, such a package can point `main` and `types` at its TypeScript source (`"main": "src/index.ts", "types": "src/index.ts"`): the rebuild compiles it while bundling and saves the source as its declarations. A package that names a built entry, such as `dist/index.js`, must keep that output in the template; when an entry is missing, the rebuild stops and says which. It then bundles every package the template imports into `template/vendor/`: `modules/` (ES modules, shared code split into chunks, CSS beside them), `types/` (the declarations those packages reach, in `types/packages/` by package name, so `.gitignore` rules for `node_modules` keep them), `LICENSES/` and `manifest.json` (packages and versions, the lockfile's hash, and which import maps to which module).

A book never contains installed packages, so it stays small: a `template/node_modules` folder from before is not used, and the Book check says so; **Rebuild Template Dependencies** offers to move it to the Trash. Books never read `node_modules`: book revisions, the folder watcher and **Save a Copy** skip it. Opening, previews, the Book check and export resolve package imports only through `vendor/manifest.json`, so a book renders the same code on every Mac, and the template hash, which covers `vendor/` but not `node_modules/`, identifies that code. A package import missing from the manifest is a compile error pointing at the rebuild, and so is a relative import into `node_modules/` (or a dot folder), which the template hash and copies leave out. When `package-lock.json` changes after a rebuild, the Book check warns (`template-dependencies`) and the book keeps the saved bundle until you rebuild. Exported templates and the library include `vendor/` and leave out `node_modules/`.

- **React** is the app's: packages that import `react` get the host's React and its hooks. React components from packages, including `memo` and `forwardRef` components such as react-map-gl's `<Map>`, are valid JSX in templates and type-check with their props. Bundling `react`, `react-dom` or `imageflow` is refused.
- **Types:** the rebuild resolves each import as written, subpaths included, through the package's `exports` (`types` conditions), `types` and `typesVersions`, then its `@types` package, and copies the declarations it reaches into `vendor/types`, including those of linked `file:` dependencies. The type check resolves bare imports among those copies as it would in `node_modules`, so `check_book` with `typescript: true` works without `node_modules` and without hand-written forwarding declarations; problems inside third-party declarations are not reported. `manifest.json` records each typed import's declaration entry under `types`. An import without declarations is typed as `any`, with a `template-dependencies` warning. The rebuild also maps each import, and every subpath a vendored package exports with declarations (so imports used only for types, or by other packages' declarations, resolve too), to its entry in `paths` of `template/tsconfig.json` (with a `vendor/types` fallback) and excludes `vendor/` there, so code editors and a standalone `tsc` see the same declarations as the book's check. When `tsconfig.json` extends the generated `.imageflow-sdk/tsconfig.json`, the rebuild carries that file's `paths` and `files` over, since TypeScript would otherwise drop them, and the app's rebuild first refreshes `.imageflow-sdk/` from the installed app.
- **Purity still applies:** a library may run freely in an [element editor](#element-editors). In a layout, asynchronous or GPU work such as drawing a map runs inside a [`<RenderedImage>`](#rendered-images); `render` itself stays synchronous ([Render function](#render-function)).
- **Stylesheets:** a package's CSS is bundled with the template's own, and inline `data:` images in it stay inline.
- Licences: `vendor/LICENSES/` holds each bundled package's licence file. Keep it when you share the template.

Rebuilding explicitly in the app or through MCP also refreshes the book's generated `.imageflow-sdk/` and `.claude/skills/imageflow-templates/` from the installed app, including removal of obsolete generated references. These folders are generated tooling; keep personal instructions elsewhere. Opening a book does not rewrite them. After updating ImageFlow, rebuild once to update local editor types and agent guidance; MCP reference topics always come from the installed app.

## Render function

`render(context)` is called per shown layout instance (the spread or one page) and must be a pure function of its input: no state, effects, timers, randomness, or data fetching. Rendering never changes the book's saved content. Work that loads declared external resources or finishes later, such as drawing a map, goes through [`<RenderedImage>`](#rendered-images), which the host runs, waits for and checks.

Book check and export enforce the parts of this that would make a printed page depend on something outside the book. While they render, a call from template code (including bundled libraries and module setup) to `fetch`, `XMLHttpRequest`, `WebSocket`, `EventSource`, `Worker`, `SharedWorker`, `importScripts`, a GPU canvas context (`webgl`, `webgl2`, `webgpu`, `bitmaprenderer`, on `HTMLCanvasElement` or `OffscreenCanvas`), `navigator.gpu`, `setTimeout`, `setInterval`, `requestAnimationFrame` or `requestIdleCallback` is a `render-impure` error naming the API and, when it happened while a layout rendered, its spread and page when applicable. Calls made in anchor and credit declarations are attributed the same way. PDF export reports such errors and asks for confirmation before saving. A 2D canvas is allowed. While a `<RenderedImage>` is drawing, these calls are its declared work and are not recorded. The editor's own previews and element editors are not checked, so an element editor may use these APIs (see [ADR 0006](https://github.com/wirhabenzeit/imageflow/blob/main/docs/decisions/0006-template-capabilities.md)). The check reports mistakes; it is not a sandbox, and the render frames' content security policy blocks other origins regardless.

```ts
type RenderContext = {
  params: SpreadParams;                     // this spread instance
  document: DocumentParams;
  boxes: Record<BoxId, {
    params: BoxParams;
    photo?: {                               // null for an empty box
      caption?: string; title?: string; credit?: string; altText?: string; width: number; height: number;
      captured?: { dateTime: string; offset: string | null };   // read from the file (see Photo metadata)
      location?: { latitude: number; longitude: number };
      camera?: { make?: string; model?: string };
    } | null;
    text?: { title?: string; part: number; partCount: number; meta: TextMeta } | null;  // flow position and YAML header fields for Markdown boxes
  }>;
  elements: Record<ElementId, { params: ElementParams }>;
  pageNumbers: { left?: number; right?: number; number?: number };  // page numbers: left/right, or number without facing pages
  side?: 'left' | 'right' | 'page';          // definite for a page() layout; see Page layouts
  format: ResolvedFormat;                   // trim, bleed, safe area in mm, for the chosen format
  formatId: string;                         // the chosen key of `formats`, or 'default'
  spread: string;                           // this spread's ID, its entry in book.spreads (the selected spread in a layout preview)
  layout: string;                           // the layout being drawn
  mode: 'edit' | 'export';                  // 'export' for export, Book check and MCP artwork
  view: 'canvas' | 'thumbnail' | 'layout-preview' | 'export';  // where this render is shown (see below)
  edit(...paths: EditPath[]): { 'data-edit'?: string };  // marks a node for click-to-edit
  facing(): FacingPage | undefined;         // measured boxes, elements and resolved params of the facing page on a split sheet
  geometry: BoundGeometry;                  // the geometry helpers with this format applied
  PhotoBox; MarkdownBox; Element;          // the platform components, typed to this layout's IDs
  Text;                                     // shows a string parameter and makes it editable
  book: {                                   // the whole book, as seen from this spread
    pageCount: number;
    anchor(id: string): Anchor | undefined; // the anchor with this ID (see Anchors)
    anchors(id?: string): Anchor[];         // all anchors with this ID, or all anchors, in page order
    spreads: BookSpread[];                  // every spread's pages and placed photos (see Book index)
    texts: BookText[];                      // every placed text, its header fields and boxes (see Texts)
  };
};
```

A page layout receives only its own state and page number. Render it in `<Page>` and use page-local geometry; [Page layouts](#page-layouts) describes the side and composition rules.

`mode` and `view` are fixed for the whole render. `mode` is `'edit'` for every render in the editor and `'export'` for PDF export, presentation, the Book check and MCP artwork (the Book check is `'export'` here, while `RenderedImage`'s own `mode` tells it apart as `'check'`). `view` says where an edit-mode render is shown: `'canvas'` is the interactive book, the only place anyone clicks; `'thumbnail'` is the sidebar and `'layout-preview'` the Inspector's layout previews, which show what the page will look like. `view === 'export'` exactly when `mode === 'export'`. Later versions may add views, so test for a view by name (`view === 'canvas'`, `view === 'layout-preview'`) and never treat the list as complete. Show editing scaffolding, such as a placeholder that invites a click, only on the canvas:

```tsx
{!chapters.length && ctx.view === 'canvas' && <p className="hint">Story spreads appear here.</p>}
```

A layout preview shows what the selected spread would look like in another layout, so a page that leaves out a picture until it has its data (a map without its GPX file, say) can place one there anyway, with a fixed view: ImageFlow shows the picture last drawn in that layout instead of drawing it ([Rendered images](#rendered-images)).

```tsx
if (!track && ctx.view === 'layout-preview') return <MapView view={countryView} />;
```

ImageFlow's own placeholders follow the same rule: empty `PhotoBox` and `MarkdownBox` placeholders, the `ctx.Text` empty state and the inherited-text underline appear only on the canvas. Thumbnails render empty content as export does; layout previews do too, except that an empty `PhotoBox` or `MarkdownBox` shows a small photo or text glyph so the layouts can be told apart before any content is placed. One difference to know when styling `[data-empty]`: `ctx.Text` carries `data-empty` only on the canvas, so in thumbnails and layout previews an empty text renders as in export, while empty `PhotoBox` and `MarkdownBox` boxes carry `data-empty` in every view.

### Caching expensive calculations

`render` must be pure, and a pure calculation may still be expensive: parsing the same GPX file on every stage page and again in the stage table, for example. `memoize(fn)` wraps a pure function of primitive arguments so identical calls reuse its result (capability `memoize`; add `'memoize'` to `requires`):

```ts
import { file, memoize } from 'imageflow';

const parseGpx = memoize((text: string) => parseGpxText(text));
// Elsewhere, in a stage or the table:
const track = parseGpx(file(params.track)!.text);
```

- **Primitive arguments only, compared by value:** strings, numbers, booleans, bigints, symbols, `null` and `undefined`. Pass the file's `text` from `file(id)`, not its ID, so a replaced file is parsed again and an unchanged file hits the cache. An object or function argument throws a `TypeError`.
- **Results are frozen.** `memoize` freezes the returned value deeply, nested objects and arrays included. Treat the result as read-only: a caller that modifies it fails rather than corrupting what other pages receive.
- **Failures are not cached.** A function that throws throws again on the next call, so every page that uses a bad file reports its finding.
- **Bounded and cleared when the template changes.** Each memoized function keeps up to 128 results (`{ maxEntries }` sets another positive limit), dropping the least recently used. The cache lives in the render frame's template module. The editor's live sheet, the hidden Book check and the artwork capture windows stay alive across ordinary edits of the same book and template, so identical calls reuse results across edits in each view; a changed template bundle, network permission list, print format, reload or render error reloads the frame. A warm result is always identical to computing it afresh, so checks and exports print the same book.
- **Keep no other state at module level.** A cache keyed by its inputs stays correct across edits, while mutable module state that depends on the previous revision would carry over once frames are reused. Templates without the `memoize` capability may still keep a `Map` at module level keyed by the input text, under the same rules.

The Book check warns (`layout-slow`) when a layout takes 0.5 s or longer to render on a sheet, with the measured time. The usual cause is a layout that tries many candidate arrangements and does the same work again for each. Do what does not depend on the candidate once per render, before the search, and memoize pure calculations that repeat across sheets:

```ts
// Slow: every candidate fits the same titles again.
const best = candidates.find((columns) => photos.every((photo) => fits(columns, titleLines(photo.caption))));

// Once per render, before the search:
const lines = photos.map((photo) => titleLines(photo.caption));
const best = candidates.find((columns) => lines.every((title) => fits(columns, title)));
```

The time covers `render` and the components it returns, not photos, `<RenderedImage>` drawings or text flow. A memoized result counts once, on the sheet that uses it first.

### Photo metadata

`photo.captured`, `photo.location` and `photo.camera` come from the photo file's EXIF data. Each is present only when the file records it in a usable form, and all three are read-only:

- **`captured`**: `{ dateTime, offset }`. `dateTime` is the camera's local wall-clock time, `YYYY-MM-DDTHH:mm:ss`, from the time the photo was taken (or, failing that, digitized), never the file's modification time. `offset` is the recorded UTC offset, such as `'+02:00'`, or `null` when the file has none. A photo from Lightroom Classic or Apple Photos whose own record has no offset, but that has a place, takes the offset of that place's time zone at that time (a drone's photos, say). `null` means the time zone is unknown, not UTC: show `dateTime` as it is, and use `new Date(dateTime + offset)` for the instant only when `offset` is set. Placeholder dates such as `0000:00:00`, impossible dates and offsets outside −12:00 to +14:00 are left out.
- **`location`**: `{ latitude, longitude }` in WGS 84 degrees, north and east positive, rounded to 7 decimals. A coordinate without its hemisphere, out of range or with a zero denominator, or a fix the receiver marked void, gives no location.
- **`camera`**: `{ make?, model? }` as the camera records them, trimmed to at most 100 characters.

ImageFlow reads them from the original file whenever the book opens or a source changes, and never stores them in `photos.json`. Existing books therefore have them without re-importing anything, and replacing a linked photo's original refreshes them under the same photo ID, with crops and assignments unchanged. A photo without EXIF, or with EXIF ImageFlow cannot read, imports and renders as before. The user-written `caption`, `title`, `credit` and `altText` are separate and never overwritten. Writing an extracted field is rejected rather than ignored: in `photos.json` it is a validation error, and `set_photo_metadata` does not accept it.

The same fields appear on `ctx.boxes[id].photo`, on `ctx.book.spreads[].photos[].photo`, in custom editors' `context`, and in `inspect_book`'s `sources` view. [`photo-story.tsx`](examples/photo-story.tsx) builds a caption from them. Raw EXIF is not exposed.

## Rendered images

A picture that takes time to make, such as a map drawn by a WebGL library from remote tiles, renders through `<RenderedImage>` (included in the contract-1 baseline):

```tsx
import { RenderedImage } from 'imageflow';

<Element id="map" rect={rect}>
  <RenderedImage label="Map" inputs={{ style, longitude, latitude, zoom }} style={{ position: 'absolute', inset: 0 }}
    draw={async ({ width, height, pixelRatio, mode, signal }) => drawMap({ style, longitude, latitude, zoom }, { width, height, pixelRatio, signal })} />
</Element>
```

- **Drawing:** ImageFlow calls `draw` when the element mounts and again when `inputs` (JSON-like data, everything `draw` depends on) changes. It passes the box's size in CSS pixels (96 per inch), `pixelRatio` (device pixels per CSS pixel), `mode` (`'preview'`, `'check'` or `'export'`) and an `AbortSignal`. Resolve to a canvas, an `OffscreenCanvas` or an image `Blob`; ImageFlow shows it as an image that fills the box. Nothing is saved in the book.
- **Output:** `output="vector"` declares that `draw` returns SVG: it is drawn once for every view, at a `pixelRatio` of 1 (it does not depend on one), and returning pixels is an error. `output="raster"` declares pixels on purpose, such as satellite imagery or photographs. Without `output`, either is accepted, but a raster result is a `rendered-image-raster` Book check warning: a drawn picture such as a map or chart prints sharper and smaller as vectors, with the book's fonts. Prefer vectors for anything drawn.
- **Vector pictures:** resolve to SVG markup (a string), an `<svg>` element or a `Blob` of type `image/svg+xml`, and ImageFlow places the SVG into the page itself, not as an `<img>`, so the PDF gets vector paths and real text instead of pixels. Its text uses the template's own `@font-face` fonts and stylesheet like any other text on the page, so name the template's bundled families in `font-family` and keep to characters those fonts contain: PDF preflight rejects text that falls back to a system font. Stroked text (an SVG `stroke` on `<text>`, such as a label halo) prints as a Type 3 font, which preflight also rejects; draw a halo as filled copies of the text shifted around it instead. Like other SVG text, it is not part of the Book check's text-size and safe-area rules. The SVG needs a `viewBox`, which is scaled to cover the box as raster pictures are (`preserveAspectRatio="xMidYMid slice"` unless the SVG sets its own); a convenient choice is the target's `width` and `height` in CSS pixels. Its ids are made unique on the page, `<script>`, `<foreignObject>` and `on…` attributes are removed, and there is no resolution check. Because the SVG is part of the page, the template's CSS styles it too: colours written as `style="fill: var(--map-water, #cbd9d6)"` follow variables the layout sets, such as a colour theme's, without drawing the picture again (presentation attributes like `fill="…"` do not accept `var()`). Keep vector pictures to what the PDF needs: tens of thousands of paths are fine, millions make a slow, large PDF. The box carries `data-vector`; the capability is `rendered-vectors`.
- **Resolution:** previews draw at the screen's density (at most 2×; thumbnails and checks at 0.5×). Export draws at the format's target resolution ÷ 96, 300 ppi when the format sets none, so a picture is as sharp in the PDF as the format asks.
- **Waiting:** the Book check and every export page wait for all pictures on the page before they are final. Each picture may draw for 60 s (120 s in export), counted from when it starts drawing, not while it waits for others; the check or export waits as long as pictures keep finishing. In the editor and the presentation, only time the window draws counts: a hidden or minimised window, or one on another Space, gets no animation frames, which map libraries need to finish. In the editor, pictures fill in as they finish, over a striped placeholder, and the Book check lists failures as they happen and shows while pictures are still drawing. A failed picture shows its message over the picture drawn there before, if any; layered pictures that fail together, such as shaded relief under a map's lines, stack their messages. At most two draw at once in the book view and one elsewhere, so a long book does not open a GPU context per page.
- **Drawing again:** the picture is drawn again when `inputs`, the box's size or the output resolution changes. Each drawing uses the `draw` and values of the render that started it, so draw anything that must match the picture (such as a route over a map) from the same values as `inputs`.
- **Book view, thumbnails and presentation:** while a book window stays open, identical pictures can be reused across page switches, saves and presentations, in the book view as in the page and layout thumbnails. Cached pictures are restored before a replacement frame is shown, so editing one page does not blank or redraw an unchanged map on another. New pictures still draw progressively. This memory cache, shared by all open books, includes the layout, picture position, `draw`'s source, declared inputs, dimensions and pixel ratio. It is invalidated by changed network permissions, and by changed template code in the file that places the `<RenderedImage>` or in anything that file imports: an edit to a layout in `index.tsx` keeps a map placed from `map.tsx` cached, while an edit to `map.tsx`, a helper it imports or a package it uses draws the map again. Stylesheets are not counted, since vector pictures take the page's styles where they are placed; a raster picture that reads computed styles, or draws text in a template font, while drawing is not drawn again for a stylesheet edit. It holds an eighth of the computer's memory (1–4 GB), keeps each picture once, and stores raster pictures as WebP; a picture larger than 64 MB is drawn each time. The first view still needs to draw; checks, exports and printing always render afresh.
- **Layout previews:** the Inspector's layout previews show what each layout would look like for the selected spread. Drawing a map for every layout cost about a second per selected spread, so only the spread's own layout draws its pictures as they are (usually from the book view's copy). Another layout shows the same picture if it was drawn already, and otherwise the picture last drawn in that layout for another spread, so its preview has a real map, if not this spread's; a layout the book has not drawn yet is drawn once. Pass `standIn` (such as a schematic map) to show instead of drawing such a layout, or `layoutPreview="draw"` for a picture that must always match the spread, such as one that tells layouts apart. A page that places no picture until it has its data, such as a map without its GPX file, can place one in layout previews anyway (`ctx.view === 'layout-preview'`, [Render function](#render-function)), so its preview shows a real map too.
- **Cancellation:** `signal` is aborted when the element unmounts, a newer drawing replaces it, or the timeout passes; stop work and release GPU resources when it fires. A result after that is discarded, so an older drawing never replaces a newer one.
- **Too many pixels:** in a check or export, a raster picture with more than 1.25× the pixels the output asks for is scaled down to what it asks for before it is placed, and the check reports `rendered-image-oversized`. Drawing more than the target resolution only makes drawing slower; the PDF never gets the extra pixels.
- **Resolution:** a raster picture covers the box (`object-fit: cover`), so draw it at `width × pixelRatio` by `height × pixelRatio` pixels. A picture with fewer pixels on either axis fails with `rendered-image-failed`, since it would print blurred or stretched.
- **Failure:** throw or reject with a message, such as `Error('The map style could not be loaded.')`. The box shows the message, and the Book check reports `rendered-image-failed` for the element, so export stops instead of printing the page without its picture. Decide readiness yourself: the starter's map resolves on MapLibre's `idle` event and rejects on any `error` event, so a style or tile that failed to load fails the picture.
- **Timeouts inside `draw`:** when something `draw` waits for takes too long, reject with an error whose `name` is `'TimeoutError'`, as `fetch(url, { signal: AbortSignal.timeout(20_000) })` does by itself. ImageFlow also recognises a message that says "timed out" or "timeout". It then calls `draw` once more, within the time the picture has left, and if that fails too, reports `details.timedOut: 1` and that it may be temporary. Libraries may have shorter limits of their own than a picture has: `maplibre-contour` gives up on an elevation tile after 10 s unless `DemSource` gets a longer `timeoutMs`, as in the starter.
- **Network:** `draw` may reach the template's declared [`network`](#element-editors) origins once the user has allowed them; otherwise its requests are blocked and the picture fails. Its requests, WebGL contexts, workers and timers are not `render-impure`.
- `label` names the picture in messages (default `'Picture'`); `alt`, `className` and `style` apply to the box, whose class is `if-rendered-image` with `data-rendered="pending" | "ready" | "failed"`.

For a reusable map helper and vector-map example, see [SVG maps](#svg-maps).

## SVG maps

For a printable map, use `<RenderedImage output="vector">` with the starter template's `maplibre-svg` package. This is a template-local dependency, not an export of `imageflow` or a package to fetch from npm. The complete implementation is in `sample/starter/template/map.tsx`; `map-styles.ts` supplies palettes, contour tiles and attribution.

### Reuse the helper

Copy `sample/starter/template/packages/maplibre-svg/` into your template's `packages/maplibre-svg/`. Add `"maplibre-svg": "file:packages/maplibre-svg"` and the starter's pinned `maplibre-gl` version to `template/package.json` dependencies, then call `rebuild_dependencies`. Do not run npm install inside the template. The rebuild bundles the helper's TypeScript source and its declarations; no package build is needed. See [Dependencies](#dependencies).

Declare every style, tile, glyph and sprite origin in the template's `network`. The example below uses OpenFreeMap; a style with additional providers needs their origins too. Preserve the provider's attribution in the printed page or collect it through layout `credits` and `ctx.book.credits` ([Credits](#credits)).

### Minimal map element

This render fragment assumes a declared `map` element and a template with `network: ['https://tiles.openfreemap.org']`. Use it inside `<Page>` for a `page()` layout. Use the appropriate spread rectangle inside `<Spread>` for a spread layout.

```tsx
import { fonts, Page, RenderedImage } from 'imageflow';
import { drawMapSvg, projector } from 'maplibre-svg';

// The page must use this bundled font family (replace it with your own).
const labelFamily = 'Field Serif';
const safe = ctx.geometry.page('safe');
const rect = { ...safe, height: safe.height - 8 }; // reserve attribution space
const centre = { longitude: 17.75, latitude: 69.35, zoom: 8.5 };
const cssPerMm = 96 / 25.4;
const view = { ...centre, width: rect.width * cssPerMm, height: rect.height * cssPerMm };
const marker = projector(view)([17.75, 69.35]);

return <Page style={{ fontFamily: labelFamily }}>
  <ctx.Element id="map" rect={rect}>
    <RenderedImage label="Map" output="vector" inputs={view}
      style={{ position: 'absolute', inset: 0 }}
      draw={async ({ signal }) => {
        const module = await import('maplibre-gl');
        return drawMapSvg({
          maplibre: module.default ?? module,
          style: 'https://tiles.openfreemap.org/styles/positron', view, signal,
          // Inherit a bundled font from the page; omit characters it cannot set.
          text: label => fonts.settable(label, { family: labelFamily }),
        });
      }} />
    <svg viewBox={`0 0 ${view.width} ${view.height}`}
      style={{ position: 'absolute', inset: 0, width: '100%', height: '100%' }}>
      <circle cx={marker[0]} cy={marker[1]} r="4" fill="#c8432b" />
    </svg>
  </ctx.Element>
  <p style={{ ...ctx.geometry.css({ ...safe, y: safe.y + rect.height + 2, height: 6 }), margin: 0, fontSize: '8pt' }}>© OpenFreeMap © OpenMapTiles © OpenStreetMap contributors</p>
</Page>;
```

For the fonts helper's family/style arguments, see [Fonts and output](#fonts-and-output). Keep every changing draw input (including style and label options) in `inputs`. The marker and basemap must share the same view. The starter's editor saves longitude, latitude and print zoom as normal element parameters; an inset map on a split sheet is edited through MCP with the sheet ID and `page: 'left'` or `'right'`.

### Helper API and limits

- `drawMapSvg({ maplibre, style, view, signal?, ...options })` loads an off-screen MapLibre map, waits for tiles and label placement, returns SVG markup and releases the map. Tile/style failures reject; pass the host's abort signal.
- `mapToSvg(map, view, options?)` converts an already loaded, idle map.
- `projector(view)([longitude, latitude])` maps coordinates to the SVG's CSS-pixel viewBox. `view` contains longitude, latitude, zoom, width and height; size is CSS pixels at 96 per inch, not millimetres.
- Options: `font(stack)` chooses label classes/faces, `text(label, stack)` filters label text, `color(color, use)` maps paints (including CSS variables), `layers(layer)` filters layers, `avoid: [{ at: [longitude, latitude], radius }]` suppresses nearby basemap labels, and `className` styles the SVG root. Radius is CSS pixels.

The helper draws backgrounds, fills, flat extrusions, lines and symbol text. It omits icons, fill patterns, raster imagery, hillshade, line offsets and blur. It uses MapLibre's internal feature/style data, so keep the tested dependency version pinned and verify before upgrading. It does not provide a general rotated or pitched camera. Tracks, markers, custom labels and insets belong in your layout as SVG overlays. The starter demonstrates label fonts, terrain contours and theme-aware palettes.

### Shaded terrain

The helper omits hillshade, since shading has no vector form. Draw it as a raster picture of its own below the vector map, and leave the vector map's background out. This needs a terrain source in `network`, here Mapterhorn's, which the starter uses for its contour lines.

```tsx
import { RenderedImage } from 'imageflow';
import type { MapView } from 'maplibre-svg';

// Pixels cannot follow CSS variables: the colours are fixed here, to match the page's theme.
const reliefColours = {
  light: { paper: '#f5f1e8', shadow: '#8d8674', highlight: '#ffffff' },
  dark: { paper: '#1b1c1a', shadow: '#000000', highlight: '#5d5a50' },
};

export function Relief({ view, theme }: { view: MapView; theme: keyof typeof reliefColours }) {
  const colours = reliefColours[theme];
  return <RenderedImage label="Terrain" output="raster" inputs={{ view, colours }} style={{ position: 'absolute', inset: 0 }}
    draw={async ({ width, height, pixelRatio, signal }) => {
      const module = await import('maplibre-gl'), maplibre = module.default ?? module;
      const holder = document.createElement('div');
      holder.style.cssText = `position:fixed;left:-20000px;top:0;width:${width}px;height:${height}px`;
      document.body.append(holder);
      const map = new maplibre.Map({
        container: holder, center: [view.longitude, view.latitude], zoom: view.zoom, pixelRatio, maxCanvasSize: [16384, 16384],
        interactive: false, attributionControl: false, fadeDuration: 0, canvasContextAttributes: { preserveDrawingBuffer: true },
        style: {
          version: 8,
          sources: { terrain: { type: 'raster-dem', tiles: ['https://tiles.mapterhorn.com/{z}/{x}/{y}.webp'], encoding: 'terrarium', tileSize: 512, maxzoom: 12 } },
          layers: [
            { id: 'paper', type: 'background', paint: { 'background-color': colours.paper } },
            { id: 'relief', type: 'hillshade', source: 'terrain', paint: { 'hillshade-shadow-color': colours.shadow, 'hillshade-highlight-color': colours.highlight, 'hillshade-accent-color': colours.shadow, 'hillshade-exaggeration': .4 } },
          ],
        },
      });
      try {
        await new Promise<void>((resolve, reject) => {
          signal.addEventListener('abort', () => reject(signal.reason), { once: true });
          map.on('error', event => reject(event.error));
          map.once('idle', () => resolve());
        });
        const picture = new OffscreenCanvas(map.getCanvas().width, map.getCanvas().height);
        picture.getContext('2d')!.drawImage(map.getCanvas(), 0, 0);
        return picture;
      } finally {
        map.remove();
        holder.remove();
      }
    }} />;
}
```

Place `<Relief>` before the vector picture in the same `<ctx.Element>` and give both the same `view`. In the vector picture, `layers: layer => layer.type !== 'background'` lets the terrain show through; fills such as woods and water cover it unless they are left out too or translucent. Use the same paper colour as the page, so the picture has no visible edge, and pass the theme of the page rather than that of the book where a page has its own ([Page layouts](#a-page-in-the-other-colour-theme)). This terrain source answers 404 where it has no data, such as on the open sea, which fails the picture: the starter's `map-styles.ts` shows how to treat that as sea level. Credit it in the layout's `credits`. In an export, the picture is drawn at the format's resolution.

Run `check_book` with `typescript: true`, then inspect page previews and export a PDF to check vector paths, labels, attribution and bundled fonts. MCP Book check does not run PDF print preflight. See [Rendered images](#rendered-images) for host SVG handling, font limitations, caching and failures.

## Click-to-edit

`ctx.edit(...paths)` marks the node that shows parameters, so clicking it in the editor opens a popover with a control for each parameter (text field, month or date picker, segmented choice, slider, colour). Spread the result onto the node:

```tsx
<h2 {...ctx.edit('heading')}>{ctx.params.heading}</h2>
<Element id="grid" {...ctx.edit('month')}>…</Element>
```

Paths name a spread parameter (`heading`), a document parameter (`document.paper`), an element parameter (`elements.grid.firstWeekday`), or a box parameter (`boxes.hero.showCaption`). With the `spread` builder, paths are type-checked. `<Element>` is an edit target for its own parameters without marking; marks on it add more. Outside the editor the marker stays as an invisible `data-edit` attribute, so checks can name the parameter a text block shows (for example in `text-overflows-box`); the Book check warns about paths the layout does not declare. Set `precision: 'month'` on a date parameter to edit it with a month picker; the value is the month's first day.

For the common case of one string parameter shown as text, `ctx.Text` reads the value and marks the node in one step:

```tsx
<ctx.Text parameter="heading" as="h2" presentation="inline" rect={ctx.geometry.page('right', 'safe')} />
<ctx.Text parameter="boxes.hero.credit" as="figcaption" presentation="inline" placeholder="Photo credit" />
```

Prefer `presentation="inline"` for a single user-written string printed on the page, such as a heading, label or caption: the user types it where it prints, in its own type ([inline-text](#inline-plain-text-inline-text)). Leave it out (the panel) when the string is better edited beside other controls, or is not visible text. At a zoom where the text is small on screen, ImageFlow opens the panel instead; zooming in first edits it on the page.

`parameter` takes the same paths as `ctx.edit`, limited to string parameters. `as` is one of `h1`–`h6`, `p` (default), `span`, `div`, `blockquote` or `figcaption`; `className`, `style`, `rect` and `issue()` markers work as on the platform components. Pass `paragraphs` on a `multiline: true` string parameter to render one `<p>` per paragraph (split on blank lines) inside a container (`as` defaults to `'div'`, and accepts `'div'`, `'blockquote'` or `'figcaption'`), keeping inline editing and `text-overflows-box` checks working ([inline-text](#inline-plain-text-inline-text)). When the value is empty, the editing canvas shows a dimmed placeholder in the template's own type (`placeholder`, else the parameter's `placeholder`, else its label) and marks the node `data-empty`; the exported book shows the empty node. The value is rendered as text, never as HTML, and newlines follow the node's CSS `white-space`. `fallback` displays inherited text when the saved value is empty or whitespace-only, without saving it. Set `fallbackLabel` to name its source: inherited text has a dotted underline on the canvas and the popover explains what clearing the override does. `hidden` suppresses the node explicitly; whitespace never means hidden. A template can bind it to a separate visibility parameter, as the calendar does with `showPlace`. Use `ctx.edit` for nodes that combine several parameters or show more than the value.

A photo's caption is the photo's, not a parameter: print it with `<ctx.Caption box="hero" />`, which reads it from the box's photo and marks it, so clicking it types the caption on the page ([Photo captions on the page](#photo-captions-on-the-page-inline-caption)).

Templates read photo metadata (for captions) and page numbers through the context; they never receive file paths or image data, and they cannot change project data. Of a Markdown source they receive its header fields and, in a composition, its blocks ([Composing a text](#composing-a-text)).

## Anchors

A layout can declare anchors: places that other spreads refer to by ID, such as chapter openings for a table of contents or a map that a caption points to. Declare them with `anchors`, a function of the spread's saved values:

```tsx
story: spread({
  label: 'Photo and story',
  parameters: { heading },
  anchors: ({ params }) => [{ id: 'chapter', title: params.heading, side: 'right' }],
  render: (ctx) => …,
}),
contents: spread({
  label: 'Contents',
  render: (ctx) => <ol>{ctx.book.anchors('chapter').map((chapter) =>
    <li key={chapter.spread}>{chapter.title} · {chapter.page}</li>)}</ol>,
}),
// elsewhere: 'See the route on page ' + ctx.book.anchor('route')?.page
```

```ts
type AnchorDeclaration = { id: string; title?: string; side?: 'left' | 'right' };
type Anchor = { id: string; title?: string; spread: string; page: number; side: 'left' | 'right' | 'page' };
```

- **One render pass.** Page numbers depend only on spread order and layout spans, never on rendered content. ImageFlow calls every spread's `anchors` with its resolved `params` and `document` values, its `boxes` as `render` sees them, its `spread` ID and the book's `texts` before any spread renders, so every layout reads the same anchors. Like `render`, `anchors` must be a pure function of its input. An `anchors` function that throws or returns an invalid declaration is a render error naming the layout.
- **Pages follow the book.** Inserting, moving, removing or switching a spread renumbers every anchor, as it does the folios. `side` picks the page of a two-page spread and defaults to the first. A single left or right page has only one page, whichever side is named. Without facing pages every unit is one page: `side` is ignored and the anchor's `side` is `'page'`.
- **Repeated layouts.** Anchors belong to spread instances, so a layout used five times declares five anchors with the same ID. `anchors(id)` lists all of them in page order. `anchor(id)` is for an ID that one spread declares.
- **Book check.** `anchor(id)` warns `anchor-missing` when no spread declares the ID, and `anchor-ambiguous` when several do. In that case it returns the first. Both warnings are on the spread that asked. `anchors(id)` returning an empty list is not a finding.
- **Previews.** Layout-picker previews read the anchors of the book as saved, so a contents layout previews with real pages.

A Markdown box's `boxes[id].text` carries its flow position and its source's [header fields](#text-metadata), so a layout can declare an anchor where a text starts, named after it:

```tsx
anchors: ({ params, boxes }) => {
  const title = typeof boxes.body.text?.meta.title === 'string' ? boxes.body.text.meta.title : params.heading;
  return boxes.body.text?.part === 1 && title ? [{ id: 'section', title }] : [];
},
```

A page without a Markdown box of its own, such as a route map facing its day's story, reads the book's texts: `anchors` also receives `book.texts`, as [`ctx.book.texts`](#text-metadata) lists them, and `spread`, the sheet's ID (with `side` for a page layout), as `render` does:

```tsx
anchors: ({ spread, book, params }) => {
  // The text that starts on this sheet's other page.
  const day = book.texts.find((text) => text.boxes.some((box) => box.spread === spread && box.part === 1));
  const title = typeof day?.meta.title === 'string' ? day.meta.title : params.heading;
  return title ? [{ id: 'stage', title }] : [];
},
```

Both are read from the saved book before any spread renders and are frozen, like the boxes.

An anchor marks a whole page, not a point found by measuring the render. Text flow decides which page a heading inside Markdown continuation lands on, so such headings cannot be anchors yet.

### Book index

`ctx.book.spreads` lists every spread of the book in order, with its pages and the photos placed on it, for photo credits, picture indexes and contents pages. No anchors are needed for it:

```ts
type BookPhotoPlacement = { side?: 'left' | 'right'; box: string; photoId: string | null; photo: Photo | null };
type BookSpread = {
  id: string;                                  // the spread's stable instance ID
  layout?: string;                             // the shown spread layout; absent when split
  pages?: Partial<Record<'left' | 'right', { layout?: string; photos: BookPhotoPlacement[] }>>;
  pageNumbers: { left?: number; right?: number; number?: number };  // as ctx.pageNumbers
  photos: { side?: 'left' | 'right'; box: string; photoId: string | null; photo: Photo | null }[];
};
```

```tsx
for (const spread of ctx.book.spreads)
  for (const { photo } of spread.photos) if (photo?.credit) credits.push([photo.credit, spread.pageNumbers.left ?? spread.pageNumbers.number]);
```

[`photo-story.tsx`](examples/photo-story.tsx) has a complete credits layout; the photobook starter's *Picture list* page lists every photo once with its pages and credit. It works out each entry's height from its text before rendering, so it knows where every entry goes: the list continues across every *Picture list spread* in book order, the last one reports `template:picture-list-full` in the Book check when photos are left over, and `template:picture-credit-cut` names a photo whose credit or page list is too long to show in full. To find or leave out the current spread, compare with `ctx.spread`: `ctx.book.spreads.filter(({ id }) => id !== ctx.spread)`.

- **From saved data, before render.** Like anchors, the index is built from the saved book and the template's declarations before any spread renders. It never looks at another spread's rendered output, so every spread, the editor's context, MCP artwork and export read the same index, and the same book always gives the same index. It is frozen; changing it throws. The Inspector's layout previews redraw when it changes, such as when a photo is placed or its credit edited on another spread.
- **Pages.** `pageNumbers` is the spread's own `ctx.pageNumbers`: `left` and `right`, one of them for a single page at a book end, or `number` in a format without facing pages. For a spread layout, which page a box is on is the layout's business. On a split sheet each placement carries `side`, and `pages.left`/`pages.right` expose the shown page layout and photos independently.
- **Photos.** `photos` lists the photo boxes of the spread's current layout, in declaration order, including empty ones. `photoId` is `null` for an empty box. `photo` is the photo's metadata, the same object shape as `ctx.boxes[id].photo`, or `null` when the box is empty or its photo is missing from the book. A photo placed in several boxes appears once per placement. Content a spread keeps from a layout it no longer uses is not listed, and a spread whose layout the template no longer declares lists no photos. Markdown boxes are not listed.
- **No images.** The index has metadata and assignments only, no photo URLs or rendered thumbnails.

#### Texts

`ctx.book.texts` lists every Markdown source the book places, in the order the book first shows them, with its [header fields](#text-metadata) and the boxes it flows through. A page without a Markdown box of its own reads a text's header here: a map marks the places of the story on its facing page, a photo page between two story pages carries their running header.

```ts
type BookTextPlacement = { spread: string; cover?: true; side?: 'left' | 'right'; box: string; part: number;
  pageNumbers: { left?: number; right?: number; number?: number } };
type BookText = { id: string; title?: string; meta: TextMeta; boxes: BookTextPlacement[] };
```

```tsx
// The text on this sheet's other page, or around this page: the last text that starts before it.
const page = ctx.pageNumbers.left ?? ctx.pageNumbers.right ?? ctx.pageNumbers.number ?? 0;
const pagesOf = (text: BookText) => text.boxes.flatMap(({ pageNumbers: n }) => [n.left, n.right, n.number]).filter((p) => p !== undefined);
const beside = ctx.book.texts.find((text) => text.boxes.some((placed) => placed.spread === ctx.spread && placed.side !== ctx.side));
const around = ctx.book.texts.filter((text) => Math.min(...pagesOf(text)) <= page).at(-1);
const places = (beside ?? around)?.meta.places;
```

- **Example.** The photobook starter's *Inset map* marks the `places` of the story on its facing page, in print and in its map editor, and reports `template:places-invalid` for entries it cannot mark. Its *Story* page names its `section` anchor after its text's `title` where the text starts.
- **Texts on the cover.** A text on the cover ([Texts on the cover](#texts-on-the-cover)) has a box with `cover: true`, spread `'.cover'`, `part: 1` and no page numbers. It comes after the text's boxes inside the book, so `boxes[0]` is where the text starts inside the book whenever the book places it there; a text only the cover places comes after the book's texts.
- **The template chooses.** Which text a page belongs to is the layout's decision: the one beside it, the one whose pages surround it, or one a parameter names by its `id`. ImageFlow lists facts and decides nothing.
- **Pages.** `pageNumbers` are the book pages of the box's spread, or of its page on a split sheet, as `ctx.pageNumbers`; on a split sheet `side` names that page. Which page of a spread layout a box is on is the layout's business. `part` is the box's place in the chain, as its `text.part`: assigned boxes count whether or not the text reaches them.
- **Same rules.** Like `spreads`, the list is built from the saved book before any spread renders and is frozen. Only shown layouts' boxes are listed, and a source whose file is missing is listed with `meta: {}`.

Page layouts declare anchors for their own page, whatever `side` their declaration names. Two page layouts on one sheet may therefore declare two anchors with the same ID. Use `anchors(id)` when that is intentional; `anchor(id)` warns about ambiguity per asking page. Only shown page layouts contribute anchors and credits; remembered hidden layouts do not.

### Credits

A layout declares what its spreads use that needs a credit, such as the data behind a map, with `credits`. Like `anchors`, it is a pure function of the spread's saved values, here with its boxes' and elements' values too (`boxes[id].params`, and a photo box's `boxes[id].photo` metadata or null), called for every spread before any spread renders:

```tsx
map: spread({
  elements: { map: { label: 'Map', parameters: mapParameters } },
  credits: ({ elements }) => [
    { id: 'openstreetmap', text: 'Map data © OpenStreetMap contributors', url: 'https://www.openstreetmap.org/copyright' },
    ...(elements.map.params.style === 'lines' ? [{ id: 'mapterhorn', text: 'Elevation © Mapterhorn' }] : []),
  ],
  render: …,
}),
```

`ctx.book.credits` lists them for the whole book: each `id` once, with the `text` and `url` of its first declaration, the `pages` of every spread that declares it (sorted, without repeats) and those `spreads`, in the order the book first uses them. It is frozen and the same on every spread, so a credits page prints exactly what the book uses, and nothing it does not.

IDs are whitespace-free tokens; a declaration with spaces in its ID is rejected. `side: 'left' | 'right'` credits only that page of a two-page spread, such as an inset map on the right page (`{ id: 'openstreetmap', text: '…', side: 'right' }`); without it, the credit covers both pages. When a later spread declares an ID with other `text` or `url` than the first, the book keeps the first and the Book check warns `credit-conflict` on that spread and page when applicable, so give different credits their own IDs, such as `'photo-' + photo.credit`.

Mark the node that prints credits with `data-credits` and their IDs, space-separated, such as `data-credits={ctx.book.credits.map(({ id }) => id).join(' ')}`. When the whole book renders, the Book check warns `credit-unprinted` for each credit the book uses that no page marks, on the first spread that uses it, so moving credits off the maps onto a credits page never loses them. The starter prints one consolidated map-resource attribution at the foot of its last page, the Picture list, which is the only layout it offers there. It prints each resource text once without page numbers; page usage remains available in the structured index for diagnostics. Terrain attribution is included only when a map style uses it.


### Page titles

The spread list, the canvas and the Book check name each sheet by its page numbers and its layout's `label`, such as *Page 10 · Month*. A layout that names its page itself, such as a calendar page after its month, declares `title`: it returns the name, which stands in for `label` there, as in *Page 10 · October 2027*.

```tsx
month: spread({
  label: 'Month',
  anchors: () => [{ id: 'month' }],
  // Which month a page shows depends on how many month pages come before it.
  title: (ctx) => {
    const index = ctx.book.anchors('month').findIndex((anchor) => anchor.page === ctx.pageNumbers.number);
    return monthName(ctx.document.firstMonth, index);
  },
  render: …,
}),
```

- **Reads what `render` reads.** `title` receives the spread's `params`, the `document`, its `boxes` as `render` sees them, its `pageNumbers`, `side`, `format`, `spread` and `layout`, and the whole `book`, anchors included (`TitleContext`). So a name can depend on where the page is in the book, and moving or inserting pages renames them. Like `render`, it must be a pure function of its input. Pure helpers that take `Pick<RenderContext, 'pageNumbers' | 'book' | 'document'>` serve `render`, editors and `title` alike.
- **Optional.** Returning `undefined` or an empty string keeps `label`. A `title` that throws or returns anything but a string of at most 200 characters is a render error naming the layout.
- **Pages.** On a sheet shown as two pages each page layout names its own page, and the sheet's name joins the two with ` / `, as it joins their labels; a page without a `title` contributes its layout's label.
- **Only names pages.** The layout pickers, the Inspector and undo keep naming the layout by `label`: they choose or describe a layout, not a page. The cover always goes by its layout's label.
- **When it shows.** Names come from the book's last finished render, so after an edit that moves a page its old name can show until the book has rendered again.

The Wall calendar starter names its month pages this way.

## Editing UI

Saved data and its editing UI are separate. Parameters declare what is saved: IDs, types, defaults, constraints and scopes, which persistence, validation, Undo and project commands (including MCP) rely on. How they are edited is chosen at three levels, from no code to custom UI. Choose the smallest level, and the smallest editor, that does what was asked: a request for a changeable emoji is one string parameter (and a size if wanted), not a choice between emoji, text and uploaded artwork. [`editing-levels.tsx`](examples/editing-levels.tsx) shows all three.

1. **Generated controls (default).** Every parameter gets a control: text field, switch, slider and number, segmented choice or menu, colour, date or month, file chooser with import. Nothing to write.
2. **Arranged controls.** `controls` on the template, a spread, a box or an element arranges the generated controls of that scope's parameters: order, titled groups, labels, descriptions, and conditions. At the template level it arranges the document parameters in Book settings, below the fixed format choice.

   ```tsx
   controls: ['show', { group: 'Stamp', when: { show: true }, controls: [
     'text', { parameter: 'tilt', label: 'Rotation', description: 'Negative values turn it counter-clockwise.' }, 'ink',
   ] }],
   ```

   An entry is a parameter ID, `{ parameter, label?, description?, when? }`, or `{ group, description?, controls, when? }`. `when` names other parameters of the same scope and the values they must have (all must match; an array matches any of its values). For boxes, pass `controls` as `box.photo(label, parameters, { controls })` or in `box.markdown`'s options.
   - A parameter left out of `controls` gets no generated control. It keeps its value, its validation and its project commands, so use this for values only a custom editor or an agent sets. A document parameter left out of a non-empty template-level `controls` list loads with a `declaration-control-missing` warning in the Book check, since a new setting is easily forgotten there. A document editor's own parameters, and parameters a spread marks on the page as `document.<id>` with `ctx.edit` or `ctx.Text`, are exempt.
   - `controls: []` shows no generated controls for the scope while keeping every declaration. A group needs at least one entry.
   - A condition only hides a control. The value stays saved and validated, and comes back when the condition holds again. Conditions are presentation: they never remove a declaration or change a saved ID.
   - Click-to-edit follows the box's or element's `controls` for its own parameters. A parameter a node explicitly shows with `ctx.edit` or `ctx.Text` is always editable on that node.
   - The authoring types check entry IDs against the scope's parameters. Loading the template reports unknown or repeated IDs, a parameter a custom editor owns (an element editor's, or a document editor's at the template level), conditions on unknown parameters, on the control's own value, or on values the parameter can never have.
   - Controls that can hide themselves for good load with a `declaration-control-cycle` warning in the Book check: a control inside a group shown only depending on that control (a group shown while `show` is on that contains `show`), or controls whose conditions depend on each other (A shown only when B is on, B only when A is on). For layout (spread) parameters, the warning is given per spread: a spread that marks one of them on the page with `ctx.edit` or `ctx.Text` gets none, since that node's popover always shows it, while another spread of the same layout that marks none of them (for example because its values hide the marked node) gets the warning on itself. Marking a box's or element's own parameter does not count: its popover follows the same `controls` and conditions. For document parameters, the warning is dropped when any spread marks one of the cycle's parameters as `document.<id>`, since that node's popover shows it from any page.
3. **A custom editor** for an element, below.

#### What the edit bar shows: `bar`

The edit bar is the toolbar under the page: a selected photo's, a Markdown box's, and an element's inline editor. A box's bar shows the first four parameters that fit a row (switches, numbers, and choices of up to four) and keeps the others under **More settings**. `bar` chooses and orders them instead, on a box or an element, beside `controls`:

```tsx
hero: box.photo('Photo', frame.parameters, { controls: frame.controls, bar: ['shape', 'frameStroke'] }),
body: box.markdown('Story', { parameters: { columns }, bar: ['columns'] }),
phones: box.photoSet('Phone photos', { parameters: { caption }, bar: [] }),
elements: { map: { label: 'Map', parameters: mapParameters, bar: ['style'], editor } },
```

- The named parameters show in the row in that order, also one that `controls` puts in a group. Every other parameter goes under **More settings** in its usual order, with the groups and conditions of `controls`. `bar: []` shows none in the row. Without `bar`, nothing changes.
- A named parameter is skipped while `when` hides it.
- `bar` is about the declaring box's or element's own parameters. Others that a node marks on it, such as a layout setting shown in a caption, follow the usual rule: in a photo's toolbar in a row of their own, and in a Markdown box's bar in the room `bar` leaves.
- **A box's row** holds four controls, and only those that fit it. A named string, list, date, colour, file or long choice stays under **More settings**, as does every name after the fourth that shows; the Book check reports both as `declaration-bar-ignored`.
- **An element's bar** already shows every generated control, of any type and number. With `bar` it shows the named ones and puts the rest under **More settings**. That is the bar of an element with an inline editor. An element without an editor is edited in the popover, whose row follows `bar` with a box's limits: four controls, of the kinds a row can draw. An element whose editor opens as a dialog has no bar: there `bar` has no effect, and the Book check says so. A document editor's bar shows no generated controls, so document editors take no `bar`.
- `bar` changes no control's existence: a name `controls` leaves out shows nowhere (`declaration-bar-ignored`). The panel ignores `bar`.
- The authoring types check the names. Loading the template reports unknown or repeated names and a parameter the element's custom editor owns, as for `controls`.
- A `bar` on a **cover layout's box** needs `requires: ['cover-box-bar']`; nowhere else does it need an entry ([compatibility](#the-edit-bars-parameters-bar)).

Presentation uses the export artwork path (`ctx.mode === 'export'`), including final text flow and crop geometry. Templates should omit editing scaffolding there, just as for PDF output.

Photo capture time, location and camera are described under [Photo metadata](#photo-metadata). The editor's photo views also sort and group photos that have no EXIF capture time by their file's modification time, shown as an estimate; that estimate is editor-only and never reaches templates. Photo views compare camera wall times as shot, and show estimated modification times in the computer's local timezone, so mixed cameras and file dates group consistently. Sorting and grouping are per-book view preferences and do not change the rendered book.

### What the template owns and what the app draws

Editing on the page is the template's responsibility: it marks what can be edited (`ctx.edit`, `ctx.Text`, `ctx.Caption`) and may draw an editor there (`presentation: 'inline'`). The controls in the app's panel are declared by the template and drawn by the app: generated controls from `parameters` and `controls`, and a family's `choice` or `choices`. A template React component in the panel, which is a family's `picker.component` and a custom editor shown in the dialog panel, stays, but only as an optional enhancement that a host without it is to replace by a fallback the declaration already holds. Of the two, `picker.component` is deprecated: new templates declare `choice` or `choices` and no component ([Layout families](#layout-families)). A *host* is an app shell. The desktop app runs template components in its panel and has the capabilities `picker-components` and `panel-editors`. An app shell that cannot run template components in some part of its panel lacks one or both and shows the fallbacks below. The native Mac app in development (`mac/`) lacks `picker-components`: its Inspector is drawn natively, so it shows a family's axes. It has `panel-editors`, since a custom editor opens in the editor page it embeds, over the spread. The desktop app draws the fallbacks as well, so they are tested in the reference host: when a component's frame fails (the error line stays and the fallback is drawn below it), and in a test run without template frames (`IMAGEFLOW_NO_TEMPLATE_FRAMES=1`), where the panel has no frames, `capabilities` omits both names, and editing on the page by the template is unchanged. A host shows:

- for a family picker with a component: the family's declared `choices`; when it declares none, one variant of the family. The Book check warns of such a picker on every host, as `declaration-picker-component-only` where the component is drawn and as `declaration-host-picker` where it is not;
- for a custom element or document editor in the panel, `presentation: 'inline'` editors' panel fallback included: generated controls for the parameters the editor owns (an element editor's `parameters` and `spread`, a document editor's `parameters`). With the editor's frame running, the desktop app draws no such controls: a parameter an editor owns has no generated control there, because the editor is its control. The fallback needs no new declaration: the parameters' own labels, descriptions and limits are what a generated control uses, so give them ones that make sense without the editor.

Such a host is to list what degrades for a template: for each picker and editor, a `declaration-host-picker` or `declaration-host-editor` warning that names it. The desktop app lacks nothing, so it reports none; in the test run without template frames it reports them, as such a host does.

The capability names are not in a 1.0 build's list, although 1.0 draws components and editors, so adapting has two traps: `requires: ['panel-editors']` makes every 1.0 build refuse the template, and `capabilities.includes('panel-editors')` is `false` on one. List a surface in `requires` only when the template cannot work without it and 1.0 builds may refuse it. To adapt at run time, treat an absent name on a build that predates the names as unknown: a build that lists `layout-family-choices` knows the surface names, so test `!capabilities.includes('layout-family-choices') || capabilities.includes('panel-editors')` ([capabilities](#requirements-and-compatibility)).

### Where editing happens

Click a box, element, or marked node to edit it. Generated item controls and photo controls share a fixed position at the bottom center of the visible canvas; the selected item remains outlined on the page. The sidebar lists items without repeating their controls. The bars for a photo, for text typed on the page, for an inline element editor and for a Markdown box each end in **Done**, which shows the key that does the same there (↩, or ⌘↩ where Return belongs to the field). Escape closes; when text was typed and not applied, it first asks **Keep Editing** or **Discard Changes**. For a selected photo Escape is the same as Done, since every crop gesture is already saved.

- **Photo boxes:** clicking a placed photo selects it to drag and pinch. Its toolbar has a **More photo actions** menu for **Replace Photo…**, **Remove Photo** (also Backspace or Delete while the photo is selected), and **Crop Values…**, alongside the box's own parameters and any other parameters the template marks the box with (such as a spread setting shown in its caption). As in a Markdown box's toolbar, up to four short settings sit in the row and the others open from **More settings**. An empty photo box (or one whose frame the template rotates) opens a popover with **Choose Photo…** and the same settings.
- **Markdown boxes:** clicking one opens a toolbar at the same bottom-center position with its text (assign, import, show), its place in the text flow, its parameters and any parameters the template marks it with. Up to four short settings (switches, numbers, choices of up to four) sit in the bar; the others open from **More settings**.
- **Elements:** an element with a custom editor opens it at the same bottom-center canvas position, with a scrolling body and a fixed header with × to close. The canvas stays scrollable, and the element's other parameters appear below the custom controls. Spread parameters the editor declares in `spread` are edited there too; other spread parameters marked on such an element stay in the sidebar. Any other element opens a popover with its generated controls.
- **Marked nodes:** a node marked with `ctx.Text` or `ctx.edit` opens a popover for those parameters. A node smaller than the box under it wins, so a heading over a photo edits the heading. A parameter may be shown by several nodes, such as `ctx.Text parameter="heading"` on both pages: each is its own place to edit, the selection outline follows the occurrence clicked and Tab reaches each, while all of them edit the same saved value. The sidebar lists the parameter once.
- **The sidebar** holds the spread's layout, the spread parameters nothing on the page edits, content kept for other layouts, and a list of what the page edits: marked nodes such as `ctx.Text` headings (in reading order), then the declared boxes and elements. The list shows what each holds and opens the same editors, so empty, overlapping and keyboard users reach everything. Boxes and elements are told apart by identity, never by position, so two at the same place each edit their own values. A box or element the layout does not render right now opens the same bottom panel with its declared parameters and a note that it is hidden. Format and document parameters live together in the template controls, named for the template. The app header uses the book’s file name. Menus open the editing surfaces; they do not duplicate custom controls.

## Element editors

An element can supply its own editor for parameters that generated controls handle poorly, such as marking days in a calendar or panning a map:

```tsx
const calendar = { month, firstWeekday, marked };
function CalendarEditor({ values, set, readOnly }: ElementEditorProps<typeof calendar, 'month' | 'marked'>) {
  // Render any UI; call set({ ... }) to apply a change. The book preview updates while the editor stays open.
}

elements: { grid: {
  label: 'Calendar grid',
  parameters: calendar,
  editor: { label: 'Edit calendar', parameters: ['month', 'marked'], component: CalendarEditor },
} },
```

- **Opening it:** clicking the element opens a non-modal panel, and so does the element's entry in the sidebar's list. With `presentation: 'inline'` it opens [on the page](#editing-on-the-page) instead.
- **Layout parameters with it:** a task can need a layout (spread) parameter too, such as a title shown with a calendar. List those in `spread`: `editor: { parameters: ['month', 'marked'], spread: ['title'], component }`. The editor reads all layout parameters as `spread`, changes the listed ones with `setSpread(changes)` or `<Control parameter="title" scope="spread" />`, and applies those changes immediately. They stay layout parameters: saved data, MCP's `set_parameter` and other layouts that declare them are unchanged; only where they are edited moves. A listed parameter gets no sidebar control and may not appear in the layout's `controls`; each one belongs to one editor. Document settings stay read-only to element editors; a [document editor](#document-editors) edits them. Included in the contract-1 baseline.
- **One editor for the element:** parameters the editor lists are edited only by it. The element's other parameters appear below it as generated controls (arranged by the element's `controls`; in the bar of an inline editor, its [`bar`](#what-the-edit-bar-shows-bar) chooses which show in the row). Both apply valid changes as they happen; the editor's `values` follow the generated controls too. Clicking × or outside the panel first applies anything still being typed in the editor's frame, including in `<Control>` fields. If the editor fails while applying, or does not answer within a few seconds, the panel stays open with an error; after a timeout, × closes it directly. Changes already applied remain saved.
- **Typed props:** `ElementEditorProps<P, K, D, S, SK>` types the props from the element's parameters `P`, the IDs the editor lists `K`, optionally the template's document parameters `D`, the layout parameters `S`, and the layout IDs the editor lists `SK`. `spread`, `setSpread` and `Control` with `scope="spread"` use those layout types and owned IDs. `values` and `document` then have each parameter's type (an enum's options, a number, a string), `set` accepts only the editor's own parameters with values of their type, and `Control` only the editor's own parameters, so `set({ zoon: 2 })`, `set({ size: 'huge' })` for an enum without that option, or `<Control parameter="opacity" />` for a parameter the generated controls edit fail type checking. An editor typed for other parameters than its declaration lists fails too. Declare the parameters as a constant to write `typeof calendar`; an editor written inline in `editor.component` is not typed from the declaration, so annotate its props the same way. `ElementEditorProps` without type arguments keeps the untyped props.
- **Sandbox:** the component runs in a frame on the render origin with the template's CSS, like the book previews. It receives `values` (all of the element's parameters, with the draft applied), `set(changes)`, `spread` and `setSpread(changes)` (above), `document`, `format`, `readOnly`, `commit()`, `cancel()`, `Control` and `importFile`. It cannot change project data itself.
- **ImageFlow's controls inside:** `<Control parameter="track" />` draws the app's own control for one of the editor's parameters, bound to the draft: the same field, slider, choice or file chooser (with import) as the generated controls, with their validation and accessibility, in the editor's appearance. Compose it with your own UI instead of rebuilding file handling or form controls. `label` overrides the parameter's label. For a choice that is not one parameter, [`<Choice>`](#app-controls) draws the app's segmented control.
- **Files:** `importFile(accept)` asks the app to import a file into the project and resolves to its file ID, or `undefined` when the user cancels; `<Control>` for a file parameter uses it for **Choose file…**. Assign the ID with `set` to save the assignment immediately; Undo can revert the assignment while keeping the imported file in the project. `file(id)` reads the new file at once.
- **What ImageFlow owns:** the non-modal panel, × to close, Escape and ⌘↩, read-only mode, validation against the parameter schema, and saving. Each valid `set()` or `setSpread()` change is undoable. Closing leaves applied changes in place. Escape discards only uncommitted typing.
- **Applying and closing:** `set()` applies changes immediately, so `set({ ... }); commit()` applies those changes and closes; `values` catches up on the next render. `commit()` finishes the active field and closes. `cancel()` closes without applying the active field; it does not revert earlier changes. These callbacks remain available to existing custom components.
- **Changes `set()` and `setSpread()` cannot make:** a key that is not one of the editor's parameters, or a value the parameter does not allow (an enum value outside its options, a number out of range), is not applied. The other changes in the same call are. Each such problem is reported once, in the frame's console and in the dialog, with the parameters the editor edits or the values the parameter takes; it does not prevent valid edits or closing. `<Control>` for a parameter the editor does not own fails the editor with a message listing the ones it does.
- **Context:** `context` is the spread the editor was opened from, read-only, with the same values `render` reads: `spread` and `layout` (its ID and layout), `params`, `document`, `boxes` (with each photo's metadata and each Markdown box's flow position and header fields), `elements`, `pageNumbers`, `book` (page count, anchors, spreads and texts), `format` and `formatId`. The editor's own draft is applied to it: an element editor's element values (including the generated controls' draft) and the layout parameters it owns, or a document editor's own document parameters. The top-level `format` and an element editor's `document` are the context's, so they follow it too. Write helpers that need the page's place in the book against `Pick<RenderContext, 'pageNumbers' | 'book' | 'document'>`, so `render` and the editor share them instead of saving a second, possibly inconsistent value. Included in the contract-1 baseline.
- **The context follows the book; the editor's values do not.** While the editor is open, every newer render of the book refreshes `context`: moving the spread, another photo, another format, or a changed document setting the editor does not edit. The draft is kept and nothing is reported. A change to the values the editor edits is a conflict, handled as below. Deleting the spread closes the editor.
- **Changes from elsewhere:** if what the editor works on changes while it is open (a saved value after Reload or Undo, or a template edit that changes a default or a declaration of the parameters it handles), the panel says so and refuses to save; the user reopens the editor on the current values. During a reload, controls pause visibly and resume when the preview is ready. A rejected or failed save also pauses the editor with a message; reopening starts from confirmed saved values.
- **Failures:** if the component throws while rendering, in an event handler or in async work, the panel shows the error and keeps Close available, and, in the dialog panel, below the error line it draws the generated controls for the parameters the editor owns, so they can still be changed. An editor that stays on the page shows the error alone. An editor whose frame never answers keeps showing that it is loading and gets no generated controls. Earlier applied changes remain saved. The editor counts as loaded once the component has mounted.
- **Network:** a template may list HTTPS origins in `network`, such as `network: ['https://tiles.openfreemap.org']` (or `https://*.example.com` for subdomains; no paths). Importing the template into the library lists these sites, with an option to allow them in every book made from that version; **Window → Templates** shows them and can allow them or stop allowing them later. That library trust belongs to the template's hash: a book whose template still has exactly that hash needs no question. Built-in templates are trusted for the sites they declare, and so are the built-in templates of every earlier release, so a book made from an earlier version of a built-in template needs no question after an update changes it. A book you make with **New Book** from such a trusted template (or from one without sites) is yours: its template reaches every site it declares without asking, including sites you or your agent add later, and a newly declared site is only named in a notice. A book from elsewhere asks once, the first time it renders or one of its element editors opens: **Trust This Book** makes it yours from then on; until then the book stays offline, its [rendered images](#rendered-images) that need the sites fail, so the Book check reports them and export stops (each failure names, in `details.networkPending`, the sites that wait for the user's permission), and the question comes back when an editor opens. **Book → Template → Stop Trusting This Book's Template…** withdraws that trust. Once allowed, the book's element editors, previews, thumbnails, Book check and export may fetch, load images and fonts from, and open blob workers for the declared origins; undeclared origins stay blocked. Revoking the trust in Manage Templates renders open books again under the new policy, loads an open element editor again, and stops a running export, which then saves nothing. Printing such a book needs the network. Included in the contract-1 baseline.
- **An enhancement, not the only way:** the controls in the app's panel are declared by the template and drawn by the app; an editor component in that panel runs only where the host provides it (the `panel-editors` capability, which the desktop app has). A host without it shows the parameters the editor owns, `parameters` and the layout parameters in `spread`, as generated controls, with the element's other parameters. The desktop app draws them in the editor's panel, in place of the component, when it runs without template frames (a test switch, `IMAGEFLOW_NO_TEMPLATE_FRAMES=1`, which also removes `panel-editors` and `picker-components` from `capabilities`) and below the error line when the editor's frame fails; an editor `presentation: 'inline'` stays on the page either way, and its panel fallback is these controls too. Each change is one undoable edit. The fallback needs no new declaration: give those parameters labels, descriptions and limits a generated control can use, and keep every value valid on its own, since the editor's own arrangement (a map's viewport, a drawn curve) is not there to keep them consistent. The Book check of such a host is to warn for each editor it replaces (`declaration-host-editor`). See [Editing UI](#what-the-template-owns-and-what-the-app-draws).
- **Scope today:** the element's parameters and the layout parameters it lists, shown in a non-modal panel (`presentation: 'dialog'`, the default) or [on the page](#editing-on-the-page) (`presentation: 'inline'`); a sidebar placement is not available yet. Editors can read files of file parameters with `file()`, and reach remote resources only through `network`. The photobook starter's **Map** layout has a reference editor (below).

The **Map** layout (`sample/starter/template/map.tsx`) is the full-capability example ([ADR 0006](https://github.com/wirhabenzeit/imageflow/blob/main/docs/decisions/0006-template-capabilities.md)). The map uses OpenFreeMap tiles, declared in `network`, in book styles drawn for print (in `map-styles.ts`: quiet palettes without icons, place names in the book's fonts) and OpenFreeMap's own Liberty, Bright and Positron. The default, Book, follows the book's colour theme: its SVG names each colour by its palette role as a CSS variable (`maplibre-svg`'s `color` option), and the map element sets the variables from the theme's palette, so switching between the light and the dark theme recolours the map without drawing it again; Lines follows the theme too, in the page's own colour variables (ink, muted, rule, accent and paper): contour lines of the terrain, shores, rivers, roads and borders as lines, water as a faint wash, for a map that sits on the page. Its contours come from Mapterhorn's open terrain tiles (also declared in `network`, credited in the attribution), which the `maplibre-contour` package turns into contour lines inside MapLibre, so they print as vector paths too; it is the default of the **Inset map** layout, which insets the map inside a single page's margins and can face a story or any other page design. Paper, Ink, Atlas and Night are fixed palettes. A line layer on areas (a shore, say) leaves out the edges where tiles cut the area, and area fills get a hairline of their own colour so their tile edges never show as seams. Its editor runs MapLibre GL from the saved dependency bundle, shows the same palette with real colours, and is shown [on the page](#editing-on-the-page): dragging and zooming frame the map in its printed place, with the tracks, the attribution and the map title where the page draws them. It owns the view (longitude, latitude and a print zoom that is independent of the screen size), saved as ordinary parameters as you move it; its list of GPX tracks (each with a colour and a label), its country names, the style and the track width are generated controls in its toolbar, where each list is a button such as *Tracks (n)* that opens it. The base map names each country at one point, often outside a regional map; a country name (a name with a longitude and latitude) sets it where the map should show it, and the base map's labels give way to it. A button beside the zoom buttons fits the view to all tracks. The layout draws the map with a [`<RenderedImage output="vector">`](#rendered-images) through `maplibre-svg`, a small package in the template's `packages/` folder ([dependencies](#dependencies), linked with `file:`): MapLibre loads the style and tiles and places the labels off screen, and `drawMapSvg` writes the drawn features out as SVG paths, and labels the page sets in the book's fonts (a class per label role, styled in `styles.css`, with `fonts.settable` keeping only what those fonts can set). Icons, fill patterns and raster relief are left out. The package draws only the base map; what the book adds goes on top in the layout, drawn with `projector(view)` from the same package so it lines up: the starter's GPX tracks, and in your own template markers, names or insets. `avoid` keeps the base map's labels clear of such markers, and `layers` leaves style layers out. A map that cannot be drawn, for example because the map server is down, fails the Book check with `rendered-image-failed`.

For setup, a minimal vector map, helper options and supported layers, see [SVG maps](#svg-maps).

## Document editors

A template can supply an editor for document parameters, for values that belong to the whole book but are best edited where the book shows them. The wall calendar's marked dates are one document parameter, edited by clicking the days of any month page:

```tsx
function MarkedDaysEditor({ values, set, context }: DocumentEditorProps<typeof documentParameters, 'markedDates'>) {
  const month = monthFor(context); // the same helper the month page's render uses
  // ... toggle a date of `month` in values.markedDates with set({ markedDates }) ...
}

export default defineTemplate({
  parameters: documentParameters,
  editors: { markedDays: { label: 'Marked days', parameters: ['markedDates'], component: MarkedDaysEditor } },
  spreads: ({ spread }) => ({
    month: spread({ /* ... */ render: (ctx) => <ol {...ctx.edit('document.markedDates')}>{/* the days */}</ol> }),
  }),
});
```

- **Opening it:** a node marked only with document parameters one editor owns, such as `ctx.edit('document.markedDates')`, opens that editor in the same non-modal panel as element editors, at the bottom of the canvas, with the clicked spread's `context`. So does the node's entry in the sidebar's list. A node that also shows other parameters keeps its popover.
- **Ownership:** each document parameter belongs to at most one editor, and the editor's parameters get no generated control in the template controls, which say where they are edited instead. They stay ordinary document parameters: saved data, validation, Undo and MCP's `set_parameter` are unchanged. Loading the template reports an editor that names an undeclared parameter, or a parameter two editors claim.
- **Props:** `values` (only the editor's own document parameters, with the draft applied) and `set(changes)` for them. Every other setting is read from `context.document`, so there is one current copy of each; the calendar's picker reads its language there. The other props are `context`, `format` (the context's), `readOnly`, `commit`, `cancel`, `Control` and `importFile`, as for element editors. There is no `spread` or `setSpread`; a document editor edits only document parameters. `DocumentEditorProps<D, K>` types the props from the document parameters `D` and the IDs the editor lists `K`.
- **An enhancement, not the only way:** like an element editor, a document editor is a template component in the app's panel, which runs only where the host provides it (the `panel-editors` capability, which the desktop app has). A host without it shows the document parameters the editor owns as generated controls. The desktop app draws them in the editor's panel, in place of the component, when it runs without template frames (the test switch `IMAGEFLOW_NO_TEMPLATE_FRAMES=1`, which also removes `panel-editors` from `capabilities`), and below the error line when the editor's frame fails; an editor `presentation: 'inline'` stays on the page either way, and its panel fallback is these controls too. Each change is one undoable edit. No new declaration is needed, and `controls` still cannot name them. Give them labels, descriptions and limits that make sense without the editor. The Book check of such a host is to warn for each editor it replaces (`declaration-host-editor`). See [Editing UI](#what-the-template-owns-and-what-the-app-draws).
- **Conflicts:** the rules of element editors apply, with the document editor's own parameters as its values. The context refreshes on a reorder, another photo, another format or another document setting. An outside change to the parameters it edits (Undo, Reload, an agent) stops it until it is reopened. Deleting its spread, or switching that spread to another layout (which removes the node it was opened from), closes it. A save queued before such a change is not applied, so an old draft never overwrites newer values.
- **Example:** the calendar starter's day picker, shown [on the page](#editing-on-the-page): clicking a day on a month page marks it and turns that column of days into buttons, in the page's own type (the click that opens a document editor on the page also acts in it, at the same place). A click marks a date once, for the year of the page, or unmarks it; ⌥-click marks or unmarks it every year. A plain click never changes a yearly mark. In the panel (its fallback) it is a month grid with a list that offers *Unmark every year* (or *Mark every year* for a one-off date). Removing a yearly mark keeps a one-off mark of the same day. The full text stays available under *All marked days*. Included in the contract-1 baseline.

## Editing on the page

An element editor or a document editor can ask to be shown on the page instead of in the panel, with `presentation: 'inline'`:

```tsx
// One layout of the template's `spreads: ({ spread }) => ({ … })`. An element is declared in the layout that draws it.
map: spread({
  label: 'Map',
  elements: { map: { label: 'Map', parameters: mapParameters,
    editor: { parameters: ['longitude', 'latitude', 'zoom'], component: MapEditor, presentation: 'inline' } } },
  render: (ctx) => <Spread><ctx.Element id="map" rect={ctx.geometry.spread('bleed')} /></Spread>,
}),
```

- **Where it is drawn:** the component runs in its own sandboxed frame, as in the panel, placed over what it was opened from: the element, or for a document editor the marked node that was clicked (the calendar's column of days). The frame has that rectangle's printed size in CSS pixels, so the template's CSS in millimetres and points applies as on the page, and ImageFlow scales it with the page. It follows the page as it scrolls, zooms, resizes and re-renders, and as the format or layout changes the rectangle. Nothing in it is remounted by saving, by the book redrawing or by moving the canvas: a map keeps its camera, a field its focus. While the editor shows, the page hides that occurrence's own artwork, so nothing is drawn twice; the rest of the page stays visible around it, and shows through wherever the editor draws nothing. Artwork drawn over the rectangle by other nodes (a title over a map) is covered by the frame; draw it in the editor too if it matters for the composition, as the starter's map does with its title.
- **What the component receives:** the same props as in the panel, plus `presentation` (`'inline'` or `'dialog'`), so one component can serve both, such as the calendar's day column on the page and its month grid in the panel. Fill the frame (`position: absolute; inset: 0`), draw what the page draws, and make it interactive. The frame's background is transparent and its content uses light artwork colours; the panel's `--if-editor-*` appearance variables do not apply to page artwork. `--if-inline-scale` on the frame's root is the page's current scale, for UI that should keep its screen size whatever the zoom, such as map buttons: `zoom: calc(1 / var(--if-inline-scale))`.
- **Appearing without a flicker:** the page keeps its artwork, and the editor stays out of view, until the editor has mounted, its fonts have loaded and it has painted; closing removes the editor only once the page shows its artwork again. An editor that still loads something to draw, such as a map's first tiles, passes it to `waitUntil(promise)` while mounting; the editor appears when it settles, after a few seconds at most. `waitUntil` does nothing in the panel.
- **The other parameters:** an element's parameters the editor does not own are generated controls in a toolbar under the canvas, like the photo toolbar, with *Done*. A problem (a rejected change, a conflict, a failure, read-only) shows above the toolbar; nothing on the page moves.
- **Gestures and keys:** pointer, wheel and pinch gestures and keys inside the frame belong to the editor: they never select, crop or move what is under it, and book shortcuts do not run. The page outside it scrolls as usual. The frame takes focus when it opens. Escape closes it, discarding only unfinished typing; ⌘↩ and *Done* finish the active field and close. Clicking elsewhere on the page finishes the active field first, then acts on that click. Changes already applied stay saved, and each is one Undo step, as in the panel.
- **Editing on the page is the template's own.** The editor the template draws on the page is the template's responsibility, and it needs the host to draw the page. Its panel fallback, which opens whenever the page cannot show it, is a template component in the app's panel like any other (`panel-editors`): a host without it is to show the parameters the editor owns as generated controls instead (no such host exists yet) ([Editing UI](#what-the-template-owns-and-what-the-app-draws)).
- **Where it falls back to the panel:** an element whose template CSS rotates, skews or mirrors it (its on-page rectangle is only a bounding box), one too small to use on screen, or one not on the page opens in the panel, with the same component and `presentation: 'dialog'`. So does every editor of a template that does not ask for `'inline'`. The sidebar's list of a spread's elements opens the same editor as a click on the page.
- **Output stays pure:** the inline editor exists only in the editing view. Thumbnails, the Book check, clean MCP artwork and PDF export never contain it or its toolbar, and always draw the saved values with `render`.

### Appearance in custom editors

Custom editor frames follow the app's appearance automatically, including changes while a dialog is open. The app's Settings offer Light, Dark, or System (the default, following macOS). No appearance attribute or opt-in is needed. Editors must support both light and dark appearances: inherit the host's text and background colors, and use its CSS variables for custom surfaces, controls and states:

```tsx
<div style={{
  color: 'var(--if-editor-text)',
  background: 'var(--if-editor-background)',
}}>…</div>
```

Available variables: `--if-editor-background`, `--if-editor-text`, `--if-editor-muted`, `--if-editor-control`, `--if-editor-border`, `--if-editor-selection`, `--if-editor-accent`, `--if-editor-focus`, `--if-editor-marked-background` and `--if-editor-marked-text`. They update live without recreating the editor or committing its draft. The calendar starter's day picker demonstrates both surfaces and selected states. Theme variables are scoped to the editor host; use explicit authored colors for book artwork. Never apply editor appearance styles to `.if-sheet`, print output, or template artwork.

## File parameters

A parameter can refer to a file the user adds to the project, for input that is not photos or Markdown, such as a GPX track for a map:

```tsx
import { file, p } from 'imageflow';

elements: { route: { label: 'Route map', parameters: { track: p.file({ label: 'GPX track', accept: ['.gpx'] }) } } },
render: (ctx) => {
  const track = file(ctx.elements.route.params.track);   // { name, extension, text } or undefined
  …
},
```

- **Choosing:** the generated control lists the project's files with an accepted extension, offers **Choose file…** to add one and **Remove** to clear the assignment. Imports follow the book's **Assets → Copy Imported Files into Book** setting and register a copied or linked file in `project.json`; assigning it is a normal edit. Undo removes the assignment and keeps the file; clearing never deletes a file.
- **Value:** the file's ID in the project's `files` registry, or `''`. Paths in the registry are relative to the project, so moving the project folder keeps its files.
- **Content:** `file(id)` returns the file's name, extension and UTF-8 text, read when the project loads (files are limited to 20 MB). Preview and export render from the same text. It returns `undefined` when nothing is assigned or the assigned file cannot be read.
- **Diagnostics:** ImageFlow reports an assigned file that is no longer registered, missing or unreadable, or whose extension is not in `accept`, as a Book check error for that element, which requires confirmation before PDF export. An unassigned file parameter is valid. The template parses the content. If it cannot, it should render without it and report a [template finding](#template-findings) that names the element, parameter and file.
- **Example:** the starter's Map layout draws a list of GPX tracks ([List parameters](#list-parameters)) over a basemap it renders (see [Element editors](#element-editors)). A sample GPX file is available at `sample/starter/files/kvaenan.gpx`.

## Template findings

A template reports problems with its input, such as an assigned file it cannot parse, with `issue()`. Spread the result onto a rendered node, or onto `Spread`, `PhotoBox`, `MarkdownBox` or `Element`, which forward it to their own node; a hidden node works in export:

```tsx
<span hidden {...issue({
  code: 'gpx-invalid', message: source.name + ' has no track.',
  element: 'route', parameter: 'track', file: trackId, details: { points: 0 },
  suggestion: 'Assign a GPX file that contains a track or route.',
})} />
```

- `code` is lowercase (`a-z`, digits, `-`). The Book check and `check_book` report it as `template:<code>`, so it cannot collide with platform codes.
- The location is the given `box` or `element`, or else the box or element that contains the node. `parameter` names the parameter, and `file` the file ID of a file parameter; it is reported as the finding's `source`.
- `severity` is `warning` by default. `error` requires confirmation before PDF export, like other layout errors.
- `details` carries measured or related values (strings or numbers). `suggestion` is advice for a person or agent; ImageFlow never applies it.
- A finding is reported once per spread render, however many identical nodes carry it. Findings render from the same input every time, so editor, check and export report the same ones.

Report findings only with `issue()`. A `data-issue="…"` attribute written by hand is not a finding (it was one in the betas, removed before 1.0.0): the Book check reports it as a `template-issue-invalid` warning on the containing box or element, with the attribute's text and the advice to use `issue()`. An `issue()` value that fails validation is reported as `template-issue-invalid` too.

## Geometry helpers

`geometry` computes rectangles in millimetres in spread coordinates: x from the left page's trim edge (the right page starts at the trim width), y from the top trim edge. In a format without facing pages the sheet is one page, and x starts at its left trim edge. Pass a rectangle to a platform component's `rect` prop (`PhotoBox`, `MarkdownBox`, `Element`, `Text`), or `geometry.css(rect)` to any node's `style`, to position it absolutely inside `<Spread>` or `<Page>` as appropriate. Properties in `style` win over the ones `rect` sets, so `rect={area} style={{ height: 'auto' }}` lets a block grow.

A `page()` layout uses **page-local coordinates**, starting at its own left trim edge on either side. In that context, `ctx.geometry.page(area?)` takes no side, `ctx.geometry.design(canvas).page(...)` maps design coordinates to the current page, and `ctx.geometry.spread()` is a type error that throws when it runs, as a request for the facing page does. Safe and bleed insets mirror from `ctx.side`. `<Page>` exposes that side as `data-side`. See [Page layouts](#page-layouts).

For a spread layout, `ctx.geometry` holds the same helpers with the spread's format already applied: `ctx.geometry.page(side, area?)` (`ctx.geometry.page(area?)` without facing pages), `ctx.geometry.spread(area?)`, `ctx.geometry.design(canvas)` and `ctx.geometry.mirror(rect)`, plus `inset`, `grid` and `css`. The functions below remain available for helpers outside `render`. The helpers return plain numbers, so ordinary CSS and inline styles stay available, and nothing scales type.

| Helper | Returns |
| --- | --- |
| `page(format, side, area?)` | One page. `area` is `trim` (default), `safe` (the format's safe insets, with the binding inset next to the fold) or `bleed` (outer edges extended into the bleed; the fold edge stays at the fold, because a page's binding bleed shows the facing page). Works for single first and last pages. |
| `page(format, area?)` | The page of a format without facing pages: `trim`, `safe` (left and right insets) or `bleed` (all four edges). For the top-level helper with facing pages a side is required; the bound helper in a `page()` layout already knows its side. |
| `spread(format, area?)` | Both pages. Its `safe` area keeps only the outer, top and bottom insets. Throws without facing pages. |
| `inset(rect, mm \| { top, right, bottom, left })` | A smaller rectangle. |
| `grid(rect, { columns, rows?, gap?, columnGap?, rowGap? })` | Equal cells in reading order, with gaps between cells only. |
| `design(format, { width, height })` | Design coordinates. `left(x, y, w, h)` and `right(…)` map a fixed design canvas to a page (`page(…)` without facing pages), scaling x with the trim width and y with the trim height. `width(v)` and `height(v)` convert design lengths such as gaps. |
| `css(rect)` | `{ position: 'absolute', left, top, width, height }` in `mm`. |
| `mirror(format, rect)` | Flips a page-local rectangle horizontally across the trim width (`trim.width - rect.x - rect.width`), for spine-symmetric alignment with a facing page (`ctx.facing()`). |

```tsx
render: (ctx) => {
  const text = ctx.geometry.page('right', 'safe');
  const cells = ctx.geometry.grid(ctx.geometry.page('left', 'safe'), { columns: 2, rows: 2, gap: 4 });
  return <Spread>
    {(['a', 'b', 'c', 'd'] as const).map((id, i) => <ctx.PhotoBox key={id} id={id} rect={cells[i]} />)}
    <ctx.MarkdownBox id="story" rect={ctx.geometry.inset(text, { top: 20 })} />
  </Spread>;
}
```

Use `page` and `spread` for physical layouts that keep margins in millimetres on every format. Use `design` to scale a composition drawn on a fixed canvas, as the starter does. These numbers are physical lengths for CSS, unlike the structured `mm()`, `pt()` and `inch()` values used in print-format declarations. The starter's layouts use these helpers. Do not reuse a spread helper that reads both `left()` and `right()` inside a page layout; give the page helper local `page()` rectangles instead.

## Platform components

| Component | Purpose |
| --- | --- |
| `<Spread>` | Root of a spread layout. Sizes the spread to two trims plus bleed, sets geometry CSS variables, and handles page halves. |
| `<Page>` | Root of a `page()` layout. Uses page-local coordinates, exposes `data-side`, and supplies mirrored safe/bleed variables; the host composes it with its facing page. See [Page layouts](#page-layouts). |
| `<PhotoBox id>` | Renders the assigned photo with its crop (the photo always covers the box; the saved crop picks the visible region), using a preview-size image in the editor and a rendition capped at the format maximum resolution in export (300 ppi when omitted). Its element is the box's geometry and drop zone, also for a photo dragged from another photo box, which swaps the two. Users select the photo in the editor and drag and pinch it; templates do not handle the crop. A render callback as its child draws the photo with the template's own markup (see PhotoBox render callbacks). On a photo set, `item` names the item to draw, one of `ctx.boxes[id].items` ([Photo sets](#photo-sets)). |
| `<MarkdownBox id>` | Receives the flowed fragment of the assigned Markdown source. Its element is the box's geometry and drop zone: for Markdown files, texts from the strip and a text dragged from another Markdown box, which swaps the two (as `swap_content` does). `rects` draws one box over several rectangles ([One box over several rectangles](#one-box-over-several-rectangles)). |
| `<Element id>` | Wraps generated artwork so the editor can highlight it, and opens its parameters when clicked; an element can supply its own editor (see Element editors). |
| `<ctx.Text parameter>` | Shows a string parameter and makes it editable by clicking it (see Click-to-edit). Only on the render context, because it reads the layout's values. |
| `<ctx.Caption box>` | Shows the caption of a photo box's photo and makes it editable by clicking it, typed on the page and saved with the photo (see [Photo captions on the page](#photo-captions-on-the-page-inline-caption)). Only on the render context. For an item of a photo set, pass the set's ID as `box` and the item's key as `item`. |
| `<ctx.PhotoSetTarget id>` | Where a [photo set](#photo-sets) takes more photos: a drop target on the canvas, a photo glyph in layout previews, nothing in thumbnails, the Book check and export. Only on the render context, and not on the cover. |
| `asset(path)` | Resolves a file in `template/assets/` for use in `src` or CSS. |

Rules:

- Each shown layout renders one root: `<Spread>` for a spread layout, `<Page>` for a page layout.
- Each declared box is rendered exactly once through its component; each declared element at most once. A photo set is rendered as its items: each item it shows exactly once, as `<ctx.PhotoBox id={set} item={item.id} />`.
- Boxes and elements are positioned and sized by template CSS on the component's element (`className`, `style`), or by `rect` (see Geometry helpers).
- `lang` on `<Spread>`, `<Page>`, `<MarkdownBox>`, `<Element>`, `<ctx.Text>` and `<ctx.Caption>` sets the language of that part, overriding the template's `language`, as a BCP 47 tag (see [Language and hyphenation](#language-and-hyphenation)).
- `decorative` marks a component's text as ornament, so the Book check does not report it for the safe area, size or overlap (see [CSS contract](#fonts-and-output)).
- An empty box keeps its area in edit mode so it can receive drops. In export, its wrapper remains but the edit placeholder is omitted, as it is in thumbnails; templates can style `[data-empty]`. Layout previews mark each empty box with a small photo or text glyph instead, so a spread without content still shows which boxes take photos and which take text.

### PhotoBox render callbacks

A fixed CSS mask or filter on `.if-photo img` needs no callback. To compose the photo inside the template's own SVG or HTML, such as a shaped mask with an outline, a duotone filter or a photo combined with artwork, give the PhotoBox a render function as its child:

```tsx
<ctx.PhotoBox id="hero" rect={rect}>{(photo, box) =>
  <svg width={photo.box.width} height={photo.box.height}>
    <clipPath id={box.uid}><circle cx={photo.box.width / 2} cy={photo.box.height / 2} r={photo.box.width / 3} /></clipPath>
    <image href={photo.src} {...photo.image} preserveAspectRatio="none" clipPath={`url(#${box.uid})`} />
  </svg>}
</ctx.PhotoBox>
```

```ts
type PhotoRender = {
  src: string;          // the rendition ImageFlow chose (preview, thumbnail, or print-resolution file in export)
  alt: string;          // alt text, else title, else ''
  box: { width: number; height: number };                       // the box, CSS px
  image: { x: number; y: number; width: number; height: number }; // where the whole photo goes, CSS px from the box's top-left
  style: CSSProperties; // the same placement for an absolutely positioned <img>, in % of the box
  crop: { x: number; y: number; width: number; height: number };  // the visible part, as fractions of the photo
  placement: { centerX: number; centerY: number; zoom: number };  // the saved crop (or the gesture's, while cropping)
  ppi: number;          // effective resolution of the visible part at print size
};
type PhotoBoxState = { id: string; uid: string; params: BoxParams; photo: Photo | null };  // as ctx.boxes[id]
```

- **Units and coordinates.** Lengths are CSS pixels (96 per inch) of the printed page, with the origin at the box's top-left corner. They match the box's layout size whatever the editor's zoom, so an SVG sized `photo.box.width` × `photo.box.height` (or with that `viewBox`) maps one to one. `image` usually extends past the box, which clips everything to its own rectangle. For HTML, `<img src={photo.src} style={photo.style} />` places the photo the same way.
- **Honour the placement.** Draw the photo at `photo.image` (or with `photo.style`). That is what makes the printed crop the one the user chose and what the resolution check measured. ImageFlow cannot verify the geometry from the markup: finding `photo.src` in the output does not prove it is drawn in the right place.
- **What ImageFlow still owns.** Assignment and drops, the per-layout crop and its gestures, Quick Look, choosing the rendition for the editor, thumbnails and export, the `photo-resolution-low` check (computed from the box and the saved crop, as for the default renderer), and waiting for the image: the Book check, MCP artwork, and PDF export wait for HTML images and SVG `<image>` references in the callback's output to load, and report a photo that cannot be decoded. While the user crops, the callback is called again with the gesture's placement, so the mask or artwork follows the photo before the crop is saved. The editor does not cover it with a plain copy of the photo.
- **When it is called.** Only for a box with a photo that ImageFlow can show. An empty box, or one whose photo is missing, keeps the platform's placeholder and drop target, and the callback is not called. A box with `rect` is drawn at once. A box sized by CSS is measured before it is painted and drawn then. The editor's scrolling book draws callback boxes when their spread comes near the screen, as it loads default photos. Presentation draws them at once.
- **Pure.** The callback is part of rendering: the same rules apply as for `render`, and impure calls are attributed to the spread.
- **Errors.** A callback that throws fails the Book check, artwork and export like any other template error. In the editor's scrolling book, where boxes are drawn as they come near and again during crop gestures, only that box fails: it shows that the photo could not be drawn, the live Book check reports `photo-render-failed` for it, and it draws again on the next crop, size or parameter change.
- **Ids in print.** PDF export draw each page from a copy of its spread, so ids inside the copy get a suffix (`.p1`, `.p2`, …), and the copy's own references follow them: `url(#…)` in attributes and `<style>` elements, `href="#…"`, and `#id` selectors in `<style>` elements inside the spread. Selectors in the template's stylesheet cannot follow, so style callback output by class or attribute rather than by `#id`.
- **The box.** `box` has the same values as `ctx.boxes[id]` with resolved `params`, plus `uid`, which is unique in the book, for ids inside the callback's SVG. `box.photo` holds the photo's metadata and pixel size. For more than one id, derive them with a dot, such as `box.uid + '.mask'` and `box.uid + '.fade'`: box IDs never contain a dot, so a derived id cannot equal another box's `uid`. With the `spread` builder, `box.params` is typed from that box's parameters. A callback is ordinary template code, so it can be shared across boxes and layouts, packaged with the box parameters it reads (which show in the photo toolbar), and typed against them: `(photo: PhotoRender, box: PhotoBoxState<string, { tilt: number }>) => …` fails type checking on a box without `tilt`. Box parameters are one namespace per box, so prefix a treatment's parameters, and their values follow the box ID across layouts like `caption`.
- **Styling.** The default renderer's `.if-photo img` rules do not apply inside a callback box. The box gets `data-photo-render="custom"` and is a positioning context.

[`photo-frames.tsx`](examples/photo-frames.tsx) packages a shaped-mask treatment with its parameters and `controls`. The photobook starter's *Photo and note* layout draws its photo as an arch, a circle or a rectangle the same way.

## CSS contract

### Authoring

Templates style with inline React `style` objects (positions, sizes, and anything driven by parameters) and one plain CSS file (`styles.css`, plus optional imports) for fonts, Markdown typography, and rules shared across spreads. Native CSS nesting may be used. No CSS preprocessor, Tailwind, or CSS-in-JS library is part of the v1 build.

```tsx
<h1 style={{ position: 'absolute', left: '30mm', top: '40mm', color: params.accent }}>{params.heading}</h1>
<MarkdownBox id="body" className="editorial" style={{ position: 'absolute', left: '55%', top: '30mm', width: '110mm', height: '230mm' }} />
```

```css
.editorial {
  font: 10.5pt/1.45 'Source Serif 4';
  p { margin: 0; }
  p + p { text-indent: 1.2em; }
  h2 { font: 400 9pt Inter; letter-spacing: .12em; text-transform: uppercase; }
}
```

The platform validates the rendered result (computed styles and the exported PDF), so its checks do not depend on how styles were written.

### What a template may rely on

The classes, attributes and custom properties named in these pages are the contract: a template may select on them, and they keep their meaning in every 1.x version. That covers the geometry variables below, the classes and attributes ImageFlow sets and these pages describe (`if-photo` and `if-rendered-image`, `data-side`, `data-empty`, `data-photo-render`, and `data-rendered` and `data-vector` on a `<RenderedImage>`), the attributes a template sets itself (such as `data-edit`, `data-decorative`, `data-credits`, `data-caption` and `data-keep-next`) and the `--if-editor-*` variables of element editors.

Anything else in a rendered page is ImageFlow's own and can change in any release: every other `if-*` class, every other `data-*` attribute (`data-box`, `data-spread` and the like) and the elements ImageFlow wraps around a layout. Do not select on them or read them from a script. If a template needs one, ask for it to be documented.

### Geometry variables

`<Spread>` and `<Page>` set, in physical units from the resolved format:

```css
--trim-width; --trim-height;          /* one page */
--bleed-top; --bleed-bottom; --bleed-outside;
--safe-top; --safe-bottom; --safe-outside; --safe-binding;
/* without facing pages, instead of the outside and binding variables: */
--bleed-left; --bleed-right; --safe-left; --safe-right;
```

For `<Page>` the content box is always one trim. Its `data-side="left" | "right" | "page"` distinguishes the placement; outside/binding variables use that side's resolved insets. Position artwork locally rather than using spread-wide `.left-page` or `.right-page` classes.

Without facing pages the content box is one trim (`--trim-width` by `--trim-height`) and there is no gutter.

The spread's content box is the two trims side by side (`2 × --trim-width` by `--trim-height`), with the gutter at 50 %. Coordinates are relative to the trim; the platform adds the bleed outside. Utility classes extend an element into the bleed: `.bleed` (all outer edges it touches), `.left-page`, `.right-page` (position a full page, including its outer bleed).

### Markdown

Template CSS styles the elements inside a `MarkdownBox`: `p`, `h1`–`h6`, `em`, `strong`, `a`, `ul`, `ol`, `li`, `blockquote`, `code`, `hr`, and two elements a text may contain where its syntax has them:

- `mark` for a highlight. The platform shows it like the text around it (no background, the same color), so a highlight is only seen where the template styles it, for example `mark { background: #f3e7b3; }`.
- `blockquote[data-callout]` for a callout, with its type in lower case (`data-callout="warning"`), and the title, when it has one, as its first paragraph, `p[data-callout-title]`. The title stays with the paragraph after it, as a heading does.

Plain Markdown has neither. A text gets them from its dialect, the syntax it is written in beyond Markdown (its **Syntax** in the Inspector, stored with the text): in Obsidian's, `==…==` is a highlight and `> [!note] Title` a callout, wikilinks print as their text, and embeds and comments are left out. The platform adds and owns:

- `overflow-wrap: break-word` and `hyphens: manual` on Markdown boxes (set `hyphens: auto` to hyphenate in the book's language, see [Language and hyphenation](#language-and-hyphenation)).
- Multi-column and fragmentation properties on Markdown boxes (`column-*`, `break-*` are set by the platform; `orphans`, `widows` may be set by templates).
- Continuation classes: `.split` on the part of an element that continues in a later box, `.cont` on the continuing part. Defaults: a continued paragraph has no first-line indent, a continued list item has no marker, and a split justified paragraph justifies its last line. Templates may restyle these.
- List markers stay inside the box (`list-style-position` or sufficient padding, checked by the platform).

Not allowed in Markdown boxes: CSS counters for list numbering, `float`, `position: absolute` on content, transitions and animations.

### Language and hyphenation

Declare the book's language as `language` on the template, a BCP 47 tag such as `'de'`, `'de-CH'` or `'en-GB'` (capability `book-language`, included in the contract-1 baseline):

```tsx
export default defineTemplate({ id: 'alpenbuch', version: '1.0.0', contract: 1, language: 'de-CH', /* format, spreads … */ });
```

ImageFlow sets it as `lang` on the root element of every page it renders: the editor's book view and thumbnails, layout previews, the Book check, the presentation, MCP artwork and the exported PDF, so the text is set the same way everywhere. Without it the language is `en`. CSS that depends on the language follows it: `hyphens: auto` hyphenates by the language's rules, `:lang(de)` selects, and `quotes` and `text-transform` use the language's conventions. A tag that is not well-formed is a template error when the template loads; the tag is kept in its canonical form (`de-ch` becomes `de-CH`).

A part of the book can be in another language. `lang` on `<Spread>`, `<Page>`, `<MarkdownBox>`, `<Element>`, `<ctx.Text>` and `<ctx.Caption>` sets it inside that component, and on the template's own elements HTML's `lang` attribute does the same. A malformed tag on a component fails the spread's render with a template error that names the component. A Markdown text can declare its own language in its header, `lang: fr`, which sets it in every box the text flows through, over the box's `lang` (see [Text metadata](#text-metadata)).

Markdown boxes default to `hyphens: manual`: only soft hyphens (`&shy;`) break words. Opt into automatic hyphenation in the template's CSS, for the boxes or the elements inside them:

```css
.story p { hyphens: auto; hyphenate-limit-chars: 6 3 3; }
```

The text flow measures with the same hyphenation as the printed page, because it lays the text out in the boxes themselves. ImageFlow renders with Chromium on macOS, which hyphenates by the rules macOS ships: German (also `de-CH`), English, French, Italian, Spanish, Portuguese, Dutch, Danish, Swedish, Norwegian, Finnish, Polish, Czech and Russian among others. A language without rules is set without hyphens.

### Fonts and output

- Fonts are declared with `@font-face` in template CSS, from files in `template/fonts/`. Static files only; system fonts are not allowed. Export fails if the PDF contains Type 3 fonts or fonts not shipped with the template. These are platform rules, independent of the format: a print format has no font setting. The `output.fonts` field of the betas, which could only repeat these rules, was removed before 1.0.0, and a format that still declares it fails to load with an error that says to remove it.
- Effects that create transparency (opacity, `rgba()` fills, shadows, blend modes, filters, gradients, rounded clipping) are allowed; whether they pass depends on the format's transparency policy, checked at export.
- Text below the format's minimum size and text outside the safe area are reported in edit mode.
- **Characters and strokes.** The Book check reports text whose characters the bundled font has no glyphs for (`font-coverage`, with the characters), since they would print in a system font, and stroked text (`text-stroked`: an SVG `stroke` on text or `-webkit-text-stroke`), since Chromium prints stroked glyphs as a Type 3 font. Both cover text inside SVG too, such as the labels of a vector map. Draw a halo as filled copies of the text shifted around it instead of a stroke.
- **`fonts`** (capability `font-coverage`) tells template code which characters its fonts can set, for text it draws itself, such as labels from map data: `fonts.missing(text, { family, weight?, style? })` returns the characters that cannot be set, `fonts.settable(text, font)` returns the text without them (letters with marks fall back to their base letter, ş → s), and `fonts.list()` the bundled faces. `family` may be a fallback stack, as a CSS string or a list: each character counts as settable when any bundled family of the stack has it, as the browser falls back character by character; the Book check reads text's whole `font-family` stack the same way. Faces are matched as the browser matches them (style, then weight by the CSS font matching rules: a request of 400 prefers 500 to 300), and a face's coverage is its font file's character map, narrowed by its `unicode-range`. An SVG picture placed in the page needs no embedded fonts: its text uses the template's `@font-face` families by name, or by a class the template's CSS styles.
- **Decorative type.** Display type that deliberately runs off the page, or sits behind other type, would raise these findings on every spread that uses it. Mark it `decorative` (a boolean prop of `ctx.Text`, `PhotoBox`, `MarkdownBox` and `Element`, or `data-decorative` on any node) and the Book check skips the text inside it for safe-area, minimum-size, overflow and overlap findings. PDF output is unchanged: the page edge still cuts the text, so only mark type whose cutting is intended. A Markdown box's text-flow overflow, which loses text, is still reported. Text inside SVG is already skipped by these checks.

## Validation

When the template is loaded:

- `id`, `version`, `contract` present; contract version supported; every capability in `requires` provided by this app.
- Exactly one of `format` or `formats`. Unknown declaration properties and `spreadFor` document mismatches are warnings (see [Declaring layouts](#declaring-layouts)).
- Unique, stable identifiers for spreads, boxes, elements, and parameters; valid parameter defaults.
- A valid print format.
- Unique `flowOrder` among Markdown boxes of a spread.
- A box ID has one box type, and a parameter ID one parameter type within its scope, across all layouts (see [Switching layouts](#switching-layouts)).

When a spread renders:

- Every declared box rendered once; no undeclared box or element ids.
- Assigned files of file parameters exist, are readable, and have an accepted extension; template findings from `issue()`.
- Valid anchor declarations; each `ctx.book.anchor(id)` lookup finds exactly one anchor (otherwise a warning).
- At most one page of a split sheet calls `ctx.facing()` (otherwise a `facing-cycle` warning on both sides).
- No rendered content extends beyond the spread's bleed (Markdown overflow is handled by the flow and reported as unplaced text).

At export:

- The format's checks: page count rule, transparency policy, fonts, resolution of each placed photo, file size. A page count the format does not take, or book ends that do not fit it (`page-sequence`), is a warning while the book is edited and checked, naming the pages to fill or remove ("2 pages to fill before export, or 2 pages to remove"); export and the proof report it as an error. A layout of the wrong kind or side for the format (`layout-format-mismatch`) is an error everywhere.

Errors in edit mode appear in Book check. PDF export reports layout errors and PDF preflight failures, then asks whether to export anyway. It still requires a successful render and correct PDF page count and dimensions. Warnings do not require confirmation.

### Finding codes

Book check, PDF export and `check_book` report findings with stable kebab-case codes (template findings from `issue()` are prefixed with `template:`). Tool-call failures use SCREAMING_SNAKE error codes instead ([Authoring workflow](#verifying)).

#### Template and declarations

| Code | Meaning |
| --- | --- |
| `template-compile-error` | Template TSX/CSS failed to compile or bundle. |
| `template-declaration-invalid` | Template declaration failed schema validation. |
| `template-id-mismatch` | Template `id` differs from the book's saved template ID. |
| `template-dependencies` | Template npm dependencies are missing or out of date. |
| `template-preview-aspect` | Template `preview` image aspect ratio differs from the default format. |
| `template-preview-invalid` | Template `preview` image is missing, unreadable or too large. |
| `declaration-unknown-property` | Unknown property in a declaration, with a "did you mean" hint. A 1.0 build reports `choices` beside a picker component this way and suggests renaming it to `choice`: the warning is harmless, and the rename would make the template fail to load there ([Layout families](#layout-families)). |
| `declaration-document-mismatch` | A `spreadFor` layout expects document parameters the template does not match. |
| `declaration-control-missing` | `controls` references a parameter ID not declared in that scope. |
| `declaration-control-cycle` | `controls` `when` conditions form a cycle. |
| `declaration-bar-ignored` | A box's or element's `bar` names a parameter its edit bar does not show in the row (it cannot draw it, it is the fifth or later, or `controls` leaves it out), or the element's editor opens as a dialog and so it has no bar ([`bar`](#what-the-edit-bar-shows-bar)). |
| `declaration-ends-missing` | A `single-pages` format has no layout allowed on a book end. |
| `declaration-span-unused` | A declared layout's `span` cannot be used in any format of the template. |
| `declaration-picker-component-only` | A layout family's picker is a component with no `choices`, so an app that draws its own controls could show only one variant of it. `picker.component` is deprecated: declare the family's `choices`. A host without `picker-components` reports `declaration-host-picker` instead. |
| `declaration-host-picker` | Only for a host without `picker-components` (the desktop app has it; the native Mac app in development does not): a family's picker component is to be replaced by its declared choices, or by one variant. |
| `declaration-host-editor` | Only for a host without `panel-editors`: a custom editor's parameters are to be shown as generated controls. |
| `typescript-error` | TypeScript diagnostic reported when `check_book` runs with `typescript: true`. |
| `typescript-unavailable` | TypeScript checking could not run. |

#### Book, sequence and layouts

| Code | Meaning |
| --- | --- |
| `book-empty` | The book has no spreads yet. |
| `format-unavailable` | The saved format ID is no longer offered by the template. |
| `page-sequence` | Page count or book ends do not fit the format (warning in edit/check, error in export/proof). |
| `layout-format-mismatch` | A spread or page uses a layout whose `span` or `sides` do not fit the format. |
| `layout-render-failed` | A spread or page layout threw while rendering. |
| `layout-error` / `layout-warning` | General layout render error or warning without a narrower code. |
| `layout-slow` | A layout takes 0.5 s or longer to render on a sheet ([Caching expensive calculations](#caching-expensive-calculations)). |
| `render-impure` | Render read time, randomness or other state outside its inputs. |
| `outside-bleed` | A rendered box or element extends outside the spread's bleed. |
| `parameter-invalid` | A saved parameter value does not fit the current declaration. |
| `content-undeclared` | Saved box content does not match any box of the template. |
| `element-undeclared` | Saved element settings do not match any element of the template. |
| `edit-path-unknown` | `ctx.edit()` references an undeclared parameter path. |
| `anchor-missing` | `ctx.book.anchor(id)` looked up an anchor no spread declares. |
| `anchor-ambiguous` | Several spreads declare the same anchor ID requested by `ctx.book.anchor(id)`. |
| `facing-cycle` | Both sides of a split sheet called `ctx.facing()`. |
| `credit-conflict` | Two spreads declared the same credit ID with different text or URL. |
| `credit-unprinted` | A declared credit is not marked with `data-credits` on any page. |
| `template:<code>` | Custom finding reported by the template via `issue({ code, message })`. |
| `template-issue-invalid` | Malformed `issue()` payload or raw `data-issue` attribute. |

#### Photos, rendered pictures and sources

| Code | Meaning |
| --- | --- |
| `photo-box-empty` | A photo box has no photo assigned. |
| `photo-set-below-min` | A photo set holds fewer than its declared `min` photos. |
| `photo-set-over-max` | A photo set holds more than its declared `max` photos (excess photos do not print). |
| `photo-resolution-low` | A placed photo prints below the format's minimum resolution. |
| `photo-missing` | The assigned photo ID is missing from the book. |
| `photo-decode-failed` | A photo image could not be decoded. |
| `photo-render-failed` | A `PhotoBox` render callback threw. |
| `photo-preview-loading` | A photo preview is still loading from its source. |
| `rendered-image-failed` | A `<RenderedImage>` threw, rejected or timed out. |
| `rendered-image-raster` | An undeclared `<RenderedImage>` returned pixels instead of SVG vectors. |
| `rendered-image-oversized` | A `<RenderedImage>` produced an oversized bitmap. |
| `source-unavailable` | A placed linked or external source's original is missing, offline, denied or unapproved. |
| `source-mirrored` | A linked text or file is being read from its mirrored copy because the original is away. |
| `source-out-of-date` | A linked Lightroom preview is older than its latest Develop edit. |
| `source-reshaped` | A photo's aspect ratio changed in its source since it was placed. |
| `project-input` | An unplaced linked asset is unavailable. |
| `file-missing` | A parameter's assigned file is no longer in the book. |
| `file-unreadable` | A parameter's assigned file could not be read. |
| `file-type` | A parameter's assigned file does not match `accept`. |

#### Text and fonts

| Code | Meaning |
| --- | --- |
| `text-source-missing` | The assigned Markdown text is missing from the book. |
| `text-overflow` | Markdown text has leftover content that does not fit its boxes. |
| `text-box-unused` | A Markdown box in a flow chain received no text because the text ended earlier. |
| `text-band-too-tall` | A multi-rect Markdown heading band is taller than a rectangle in `rects`. |
| `text-too-small` | Rendered text is smaller than the format's `minTextSize`. |
| `text-outside-safe-area` | Rendered text extends outside the format's safe area. |
| `text-overlap` | Two rendered text blocks overlap. |
| `text-clipped` | Rendered text is clipped by its container. |
| `text-overflows-box` | Rendered text runs past its container's bounds. |
| `text-stroked` | Text uses `-webkit-text-stroke`, which print export rejects. |
| `text-frontmatter-invalid` | A Markdown source's YAML header could not be parsed. |
| `text-lang-invalid` | A Markdown source's `lang` header is not a valid BCP 47 tag. |
| `text-composition-failed` | A `compositions` function threw while composing a text. |
| `text-composition-mixed` | Boxes in the same text flow chain name conflicting compositions. |
| `font-load-failed` | A `@font-face` font could not be loaded. |
| `font-coverage` | Text uses characters missing from the template's bundled fonts. |

#### Cover, export and check requests

| Code | Meaning |
| --- | --- |
| `cover-page-count` | The cover needs a supported interior page count; preview uses a provisional count. |
| `cover-page-sequence` | Interior page sequence errors must be fixed before exporting the cover. |
| `cover-layout-unavailable` | No valid cover layout is selected for the format. |
| `cover-text-near-fold` | Text on the cover sits inside a fold-avoidance zone. |
| `pdf-resource` | PDF preflight found an unembedded font, Type 3 font, forbidden transparency or missing resource. |
| `pdf-file-size` | Exported PDF exceeds the format's `maxFileSize`. |
| `invalid-check-request` | A `check_book` request had invalid arguments. |
| `revision-conflict` | The book changed before a draft or page-number preview check ran. |
| `source-changed` | Book files kept changing while `check_book` waited for them to settle. |
| `fixture-render-failed` | A synthetic fixture spread failed to render in `check_book`. |
| `context-input-unavailable` | A requested file in `get_authoring_context` could not be read. |

## Stored project data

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

### Page states

A spread shown as two pages stores `split: true` and `pages.left`/`pages.right`, each with `definition`, `params`, `boxes` and `elements`. A page without a definition is blank. The spread's own `definition`, `params`, `boxes` and `elements` remain its remembered spread state while the pages are shown. When merged, `split` is removed and the page states remain remembered. Replaced content is stored in `displaced`: entries have `from: 'spread' | 'left' | 'right'`, `box` and the saved box `state`.

The same `hero` ID on the left and right is two assignments, addressed by page. A layout switch can move a whole box state, including focus, box parameters and per-layout crops, between these states. See [Switching layouts](#switching-layouts) for matching, memory and replacement rules.

### Photo sets

A spread or page state that holds items of a [photo set](#photo-sets) stores their order in `sets`, by set ID, and each item as an ordinary photo box state in `boxes`, under its key:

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

Any stored page state, split sheet or displaced content requires book `schemaVersion: 2`. Books without them remain format 1. Older apps refuse format 2 rather than dropping page data. Never edit manifests directly while the book is open; use page-addressed MCP commands for these edits ([Page layouts](#page-layouts)).

Template `openingSpreads` may also declare page pairs for new books. Those declarations use `layout` and optional `params` per side; the created project stores them as `pages` with `definition`, alongside `split: true`. See [Template library](#template-library).

## Authoring and compatibility details

Use the generated `.imageflow-sdk/tsconfig.json`, or a project `tsconfig.json` that extends it, to check templates without installing host packages. Run `npm run generate:authoring` and `npx tsc -p sample/starter/template` in this repository. For layouts in their own files, export the document parameters and a builder made from them:

```tsx
// document.ts
export const documentParameters = { accent: p.color({ label: 'Accent', default: '#223344' }) };
export const spread = spreadFor(documentParameters);

// spreads/story.tsx
export const story = spread({
  label: 'Story',
  parameters: { heading: p.string({ label: 'Heading', default: '' }) },
  render: (ctx) => <Spread>
    <ctx.Text parameter="heading" as="h1" style={{ color: ctx.document.accent }} />
  </Spread>,
});
// index.tsx: defineTemplate({ …, parameters: documentParameters, spreads: { story } })
```

Helpers shared between layouts can take a slice of the typed context, such as `Pick<RenderContext<{ label: string }, typeof documentParameters>, 'document' | 'geometry'>`, as the starter's `Paper` and `PagePaper` do. `mm`, `pt`, and `inch` produce structured lengths for the print-format declaration; use CSS strings such as `'30mm'` in React styles. They are not CSS values.

`MarkdownBox` accepts `columns` (default 1, rounded and clamped to 1–6). Use `style={{ columnGap: '5mm' }}` for the gap. Text continues down each column, then through the next assigned box in spread/flow order. Expose a box parameter and pass its resolved value to `columns` if users should control it. Column layout remains platform-owned; avoid overriding its flow machinery with CSS. `rects` draws one box over several rectangles, such as both pages of a spread; `alignHeads` starts their columns level below a head that opens the box (see [One box over several rectangles](#one-box-over-several-rectangles)).

Numeric `step` is a control increment, not a runtime divisibility constraint. Month precision changes the picker; it writes `YYYY-MM-01`, but existing valid ISO dates are not normalized. Use first-of-month defaults and bounds for month parameters.

Adjusting a selected photo draws it over the box's on-screen rectangle, so it assumes the box is upright. If template CSS rotates or skews a `PhotoBox` (or an ancestor inside the spread), the editor offers only the numeric crop values for it. Clicks act on the box or element drawn on top, in document order; content stacked with `z-index` is not accounted for.

Identifiers start with a letter or digit, then contain letters, digits, underscores or hyphens; reserved Object prototype names are rejected. Dots separate edit-path scopes and cannot occur in identifiers. PhotoBox, MarkdownBox and Element automatically expose their declared parameters; explicit edit marks add parameters. Ordinary nodes need `ctx.edit` or `ctx.Text`. Exported artwork keeps the invisible `data-edit` marks, so checks can name the parameter a text block shows. Avoid overlapping targets or marking several nodes with the identical path list: the current editor identifies targets by spread and path list.

### Persistence and evolution

`project.json` has `schemaVersion` (the lowest book format that holds the book's data, currently up to 7: 1 base, 2 page states — [ADR 0009](https://github.com/wirhabenzeit/imageflow/blob/main/docs/decisions/0009-page-templates.md), 3 exterior cover, 4 non-file provider photos — [ADR 0011](https://github.com/wirhabenzeit/imageflow/blob/main/docs/decisions/0011-lightroom-classic.md), 5 rotated or mirrored placed photos, 6 texts written in a dialect of Markdown — [ADR 0015](https://github.com/wirhabenzeit/imageflow/blob/main/docs/decisions/0015-external-text-sources.md), 7 photo sets — [issue 423](https://github.com/wirhabenzeit/imageflow/issues/423)), `title`, optional `bookId`, `importMode`, `format`, `cover`, `template: { id, version, hash? }`, document `params`, `texts` and `files` registries, and ordered `spreads`. Each spread has `id`, `definition` (its current layout), and one `params`, `boxes` and `elements` state shared by all its layouts, with `sets`, the order of each photo set's items, when it holds any ([Photo sets](#photo-sets)); see [Switching layouts](#switching-layouts). The example above shows one spread, not a complete project. Photo metadata is keyed by stable photo ID in `photos.json`; dimensions are derived from image files. Crop centers are normalized 0–1; zoom is 1–20. Constraints are checked on rendering; invalid saved values remain stored and render using defaults. Sources remain in the project even when no box uses them.

New projects copy the starter template. Updating the app does not replace existing project templates. Every supported contract-1 runtime provides the baseline above. The baseline was frozen at ImageFlow 1.0.0, the first public release: a feature added since is an extension, and a template that uses one declares it in `requires`. Keep the app and authoring declarations aligned. Renaming an ID or moving a parameter between scopes requires an explicit project-data migration; there is no automatic migration framework. Photobook starter 0.9.0 replaced the document `paper` and `accent` parameters with `theme`, moved `textSize` from the story and text layouts to the document, replaced the grids' `gutter` with the document `spacing`, removed the calendar layout (the Wall calendar starter has its own) and anchors stories as `section` under `chapter` openers; books made from earlier versions keep their own template and are not migrated.

Three deprecated features of the betas were removed before 1.0.0, without a compatibility path. A template that still uses one of the first two fails to load, with an error that names the replacement; the third is reported by the Book check:

| Removed | Use instead |
| --- | --- |
| `span: 'left'`, `span: 'right'` on a layout (a single end page drawn in spread coordinates) | A page layout: `page({ … })` from the `spreads` builder, or `span: 'page'`, with `sides: ['left']` or `['right']` to keep it to one side, rendering `<Page>` in page-local coordinates (`ctx.geometry.page(area)`, `design(canvas).page(…)`). See [Page layouts](#page-layouts). |
| `output.fonts` in a print format or cover format | Nothing: remove the field. Print always rejects Type 3 fonts and fonts outside the template bundle. |
| A `data-issue="…"` attribute written by hand | `issue({ code, message, … })`, spread onto the node ([Template findings](#template-findings)). The hand-written attribute is reported as `template-issue-invalid` and no longer as the template's own finding. |

A book whose template copy used `span: 'left'` or `'right'` keeps its saved content: an end page stays one unit under the same layout ID, so only the template has to change.

Before 1.0.0 these names of the template API changed, without aliases. A template written for a beta has to be changed by hand; the built-in templates were (Photobook starter 0.14.0, Wall calendar 1.3.0, Typography 0.2.0), and the starter's `CHANGELOG.md` says where.

| Before | From 1.0.0 |
| --- | --- |
| `ctx.page` (render and editor context) | `ctx.pageNumbers` |
| `page` of a spread in `ctx.book.spreads` | `pageNumbers` |
| `page` of a photo in `ctx.book.spreads[].photos` | `side` |
| `page` of a box in `ctx.book.texts[].boxes` | `side` |
| `ctx.book.pages` | `ctx.book.pageCount` |
| `ctx.interiorPages` (cover layouts) | `ctx.interiorPageCount` |
| `parts` of a Markdown box's `text` | `partCount` |
| `output.resolution: { minimum, target, maximum }` | `{ min, target, max }` |
| `output.minimumTextSize` | `output.minTextSize` |
| `output.maximumFileSize` (formats and cover formats) | `output.maxFileSize` |
| `output.maxFileSize: { pages, cover }` of a format | `output.maxFileSize`, a number of bytes; the cover's limit is the cover format's `output.maxFileSize` |

A template that declares one of the old `output` names, or `maxFileSize` as an object, fails to load, with an error naming the old field and the new one. An old context name reads as `undefined`: type checking the template (`tsc`, or `check_book` with `typescript: true`) reports each use, and without it a page number is missing or the layout fails to render with the JavaScript error. `anchor.page`, `geometry.page()`, the `page` builder, `<Page>`, `credit.pages` and a spread's `pages` in `ctx.book.spreads` keep their names.

### Panel components and hosts

Controls in the app's panel are declared by the template and drawn by the app; a template component there (a family's `picker.component`, a custom editor in the panel) is an enhancement that a host without it is to replace by a fallback the declaration already holds. The desktop app draws every component. The native Mac app in development draws a family's axes in place of its picker component, and opens custom editors as the desktop app does. Two additive capabilities name the surfaces, `picker-components` and `panel-editors`, appended after the contract-1 baseline ([capabilities](#requirements-and-compatibility)); contract 1 itself is unchanged. A template written for 1.0 loads and behaves as before in the desktop app, which has both. The only new finding for such a template is `declaration-picker-component-only`, a warning, for a family picker that is a component with no `choices`.

`picker.component` is deprecated: a new template declares `choice` or `choices` alone, and an existing one keeps working in the desktop app ([Layout families](#layout-families)). For a template that keeps its component, the form that works on every build is a `component` with `choices` beside it (one axis for a single tag). A 1.0 build ignores the extra key and draws the component, so the template needs no `requires` entry. That build shows the warning `declaration-unknown-property`, "layoutFamilies → *family* → picker: ImageFlow does not know property choices and ignores it", with the suggestion "Rename choices to choice". The warning is harmless. Do not follow the suggestion: 1.0 accepts exactly one of `choice` and `component`, so a template with both fails to load there, and this build rejects the pair as well. A picker of `component` with `choice` is not valid on any build.

The names `picker-components` and `panel-editors` do not exist in 1.0's capability list, although a 1.0 build draws components and editors. `requires: ['picker-components']` (or `'panel-editors'`) therefore makes every 1.0 build refuse the template, and `capabilities.includes('picker-components')` is `false` on one. Declare the fallback instead and list a surface in `requires` only when the template cannot work without it and 1.0 builds may refuse it. To adapt at run time, treat a missing name on a build that predates the names as unknown, not as a host that lacks the surface. A build that lists `layout-family-choices` knows the surface names, so the test is `!capabilities.includes('layout-family-choices') || capabilities.includes('picker-components')` (the same for `panel-editors`).

### The edit bar's parameters (`bar`)

`bar` on a box or element ([Editing UI](#what-the-edit-bar-shows-bar)) is an addition after 1.0. Contract 1 is unchanged, a template without `bar` behaves as before, and no book data is involved. What a 1.0 build does with a template that declares it depends on where it is:

| `bar` on | A 1.0 build | `requires` |
| --- | --- | --- |
| A photo or Markdown box of a spread or page layout | Loads and shows its first four. A box written as an object gets `declaration-unknown-property` for `bar`; `box.photo`, `box.markdown` and `box.photoSet` of 1.0 drop the option without a warning. | None |
| A photo set | The same | None |
| An element, of a spread, page or cover layout | Loads with `declaration-unknown-property`; its element bar shows every control. | None |
| A box of a cover layout | Refuses a box written as an object, as an unknown key. | `'cover-box-bar'`, which makes 1.0 say that the template is for a newer ImageFlow |

The entry is required on a cover box however the box is written, so a template with one does not load on 1.0. Leave `bar` off cover boxes to keep 1.0 builds.

`bar` is now a checked property. A template that already had a property named `bar` on a box, photo set or element for another purpose, which 1.0 only reported as unknown, fails to load if that value is not a list of the scope's own parameter names. No released template or sample has one.

### Preview limitations

The editor renders the whole book for the canvas and again for thumbnails. Layout choices render independently and restart Markdown from the beginning; they are composition previews, not previews of the actual continuation fragment. Review the main book and exported proof for final flow. Large-book latency and memory use need separate measurement.

The API is the in-process `imageflow` template module. There is no documented public REST or automation API. The messages between the app and its pages (`src/page-protocol.ts`, `src/desktop.ts`) are internal implementation details.

### Enum maps and scaled CSS lengths

`p.enum({ label: 'Language', options: { en: 'English', de: 'Deutsch' }, default: 'en' })` normalizes to the existing array-of-options declaration with labels. Keys become string saved values, including unquoted numeric keys; TypeScript checks the string default against those keys. Maps follow JavaScript property enumeration order: array index keys (such as `'2024'`) are sorted first in ascending order, then other string keys keep insertion order. Use the array form when option order must be explicit. Array options and separate labels remain supported.

`const at = ctx.geometry.design({ width: 420, height: 297 })` exposes `scaleX` and `scaleY`. `at.length(19, 'pt', 'x')` returns a CSS length, rounded to two decimal places. Choose `x`, `y`, `min` or `max` explicitly, including for type sizes; positions still scale on their respective axes. Units are `mm`, `pt` or `px`. Canvas dimensions must be positive and finite. The calendar uses the x axis to preserve its existing typography.

### Generated authoring SDK

The canonical SDK is `authoring/`. `npm run generate:authoring` generates standalone snapshots for the shipped templates; the build runs it automatically. Their tiny `tsconfig.json` extends `./.imageflow-sdk/tsconfig.json`. No template maintains a declaration copy or synchronization test.

Creating a book writes the installed SDK into `template/.imageflow-sdk/`, and the installed agent skill, with this reference and the examples, into `.claude/skills/imageflow-templates/` at the book's root, where Claude Code and other agents that read project skills find it. The skill is generated tooling; it is not a book input and not part of the template. Rebuilding the template's dependencies (the `rebuild_dependencies` agent tool or **Book → Template → Rebuild Template Dependencies**) refreshes both the SDK snapshot and the generated agent skill from the installed app, so an older book's editors, standalone checks and local agent references use the current API. Exporting a template includes a fresh snapshot in the archive for external authoring, without changing its source folder. App import discards all archive-supplied SDK folders, at any depth; new books and subsequent exports use the installed SDK instead. Existing books are never rewritten when opened. The snapshot includes React declarations (the host's React, including React's component, ref and context types that package declarations name), a standalone TypeScript configuration and `api.json` identifying contract 1 and the SDK content digest. Outside ImageFlow, run `tsc -p .imageflow-sdk/tsconfig.json`, or extend that configuration from your own `tsconfig.json`.

`.imageflow-sdk/` is reserved for generated tooling. It is excluded from template hashes, saved-input revisions and runtime imports; the app always checks against its installed SDK. Authored source and other declaration files remain part of template identity. An export may contain different tooling bytes after an app update while retaining the same authored-template hash.

### Actual element geometry in editors

`context.elements[id].rect` is the element’s measured bounding rectangle in millimetres relative to the spread’s trim origin. It comes from the current page, including CSS sizing, rather than reconstructing a whole-spread rectangle. It is `null` before the current page is ready or when the element is not rendered. CSS rotation or skew yields a bounding rectangle. Changes of format, layout, element size, or DOM content/class/style that moves an element refresh the measurements; ordinary editor draft overlays preserve them.

The map editor waits for its first measurement, uses the actual output aspect ratio and width to frame the map, and keeps its existing map stable while the book redraws. Saved map settings remain ordinary parameters.

## Inline plain text (`inline-text`)

Use `<ctx.Text parameter="heading" presentation="inline" as="h1" />` to edit a plain string on the page. It is the recommended default for a single user-written string the page prints (headings, labels, captions); opt out where the panel serves the task better. Inline text is included in the contract-1 baseline under ADR 0008 and needs no `requires` entry. Existing `Text` calls keep the parameter panel; `presentation="inline"` chooses on-page editing for a particular node, with the same word and values as an editor's `presentation` (`'dialog'`, the default, keeps the panel). Older `requires: ['inline-text']` declarations remain valid. The starter headings use it. Installed-runtime capability discovery and the generated SDK include `inline-text`.

The activated occurrence uses the template's actual font, ancestors, dimensions and CSS at page zoom. Other occurrences continue to show the confirmed parameter until Done succeeds. The parameter's scope and saved identity do not change. A custom editor that owns the parameter remains its sole editing surface: clicking that text (or using the Inspector/Tab) opens the owner, including layout parameters listed in an element editor's `spread`. The inline-text save path also rejects a draft if ownership changes before its save runs. Plain strings have no formatting; a string declared with `markdown: 'inline'` gets bold, italic and strikethrough (see below). An inline string declared `multiline: true` defaults to `white-space: pre-wrap` in both editing and artwork; template CSS classes and inline styles take precedence.

Pass `paragraphs` on `<ctx.Text parameter="intro" presentation="inline" paragraphs />` for multi-paragraph prose (such as a two-column introduction) on a `multiline: true` string parameter: ImageFlow renders one `<p>` per paragraph (split on blank lines) inside a container (`as` defaults to `'div'`, and accepts `'div'`, `'blockquote'` or `'figcaption'`), so paragraph spacing uses template CSS margins (which browsers drop at column breaks) instead of literal blank lines. In the inline editor, Enter starts a new `<p>`, Shift+Enter inserts a line break within a paragraph, ⌘/Ctrl+Enter applies, and paragraphs save joined by `\n\n`. Works with `markdown: 'inline'` as well as plain strings.

Typing is pending until Done, leaving the field, or Enter for a single line. For multiline strings, Enter inserts a line break and ⌘/Ctrl+Enter applies. Tab/Shift+Tab applies and moves to the next/previous occurrence in reading order. Discard drops pending typing at once; Escape asks first (**Keep Editing** or **Discard Changes**) when there is typing to lose. Done shows its keyboard shortcut (↩, or ⌘↩ for multiline strings). Pending typing is also backed up on this computer as it changes, so typing closed without saving for any reason (Escape, Discard, a re-render that loses the field, a reload or quit) is offered back with **Restore** the next time that field opens; a successful save of the field, or **Dismiss**, forgets it. The backups are kept per field for 30 days and are never part of the book. Whitespace-only/empty strings retain the existing placeholder and display-only fallback behavior after exit. Paste inserts plain text, normalizes CR/CRLF to LF, and replaces line breaks with spaces for a single-line parameter. Text selection, caret keys and focused typing Undo/Redo belong to the text editor; each confirmed application becomes one book Undo entry. IME Enter/Escape are left to the input method while composing; a pending flush waits for composition to end.

Application validates the complete string (including `maxLength`), checks the original parameter declaration, layout and saved value again when the shared edit queue runs, and uses the normal revision-checked project save service. Failed saves, invalid text and external conflicts keep the editor and its pending text, with a selectable copy of the draft in the error area. Conflicting typing is never silently applied over newer saved values. Recovery instructions explicitly say to fix the text, retry Done, or copy the draft and choose Discard before continuing. Discard and reopen to resolve an external conflict. Outside pointer presses cannot start canvas gestures before applying the text. Normal clicks are performed after a successful apply; browser actions requiring trusted user activation (links, file inputs and controls marked `data-requires-user-activation`) instead show “Text saved. Click again to continue.” and require a new real click. Ordinary zoom/scroll/resize follows the same editor without remounting it. If the layout changes or the occurrence disappears, the pending draft remains recoverable rather than moving to another saved parameter.

The Inspector's marked-text action opens the existing parameter control, including from the keyboard. Targets under 48 × 12 screen pixels, rotated/skewed targets and read-only projects use the existing panel; an inline session keeps its draft if the page later becomes smaller. Whole-spread views often make headings that small: they are then edited in the panel, and on the page once the view is zoomed in far enough. Keep the printed type its intended size rather than enlarging it to stay above the threshold. Thumbnails, MCP artwork captures and PDF exports use only confirmed render output, without editable nodes, draft text or editor chrome.

### Photo captions on the page (`inline-caption`)

A photo's caption belongs to the photo: it is saved with the photo and printed wherever the photo is placed. `<ctx.Caption box="hero" as="figcaption" />` prints the caption of the photo in photo box `hero` and marks it, so clicking it in the editor types the caption where it prints, in the template's own type, as an inline string is typed. Finishing saves it exactly as **Edit Caption…** does: one Undo step, the first caption of a photo switches its **Show caption** parameter on, and the new text shows at every place the photo is. While the photo is placed elsewhere too, the editor's toolbar says where ("Also on p. 12"). Captions are plain text and may have several lines: Enter inserts a line break, ⌘/Ctrl+Enter, Done or a click elsewhere finishes, and Discard (or Escape, after asking) drops the typing, which stays recoverable as for other inline strings. The node keeps its line breaks (`white-space: pre-wrap`); template CSS and `style` take precedence. Inline captions are included in the contract-1 baseline and need no `requires` entry.

```tsx
hero: box.photo('Photo', { showCaption: p.boolean({ label: 'Show caption', default: false, shows: 'caption' }) }),
// ...
<ctx.PhotoBox id="hero" rect={at.page(30, 44, 230, 190)} />
<ctx.Caption box="hero" className="caption" rect={at.page(30, 240, 230, 20)} />
```

`box` is one of the layout's photo boxes (type-checked with the `spread` builder). `as` takes the same tags as `ctx.Text` (default `p`); `className`, `style`, `rect`, `decorative` and `issue()` markers work as on the platform components. The mark renders nothing while the box is empty, as there is no photo to own a caption, and nothing while the box's `shows: 'caption'` parameter is off, so the switch and the page always agree and there is nothing to click; **Caption…** in the photo toolbar still edits it. A box that renders `ctx.Caption` counts as printing captions for **Caption…** ([parameters](#parameters)), with or without such a parameter. With the switch on and no caption yet, the editing canvas shows `placeholder` (default "Add caption") dimmed in the template's own type and marks the node `data-empty`; thumbnails, layout previews, the Book check, MCP artwork, presentation, proofs and export show an empty node. The node carries `data-caption` with the box ID in every view, as `ctx.Text` keeps `data-edit`.

The caption node edits no parameter, so it is not listed with the Inspector's marked text and `ctx.edit` cannot name it. Where it cannot be typed on the page (a target under 48 × 12 screen pixels, rotated or skewed template CSS, or a read-only book), clicking it opens **Edit Caption…** instead. Cover layouts have `ctx.Caption` too; there the caption is edited in the Inspector's cover section. A template that prints `ctx.boxes.hero.photo.caption` with its own markup keeps working, edited with **Caption…** only.

## Formatted text (`formatted-text`)

Declare a string with `markdown: 'inline'` to let its value carry inline formatting:

```tsx
heading: p.string({ label: 'Heading', multiline: true, default: '', markdown: 'inline' }),
// …
<ctx.Text parameter="heading" presentation="inline" as="h1" />
```

- **Saved value:** the string, with a small Markdown subset: `**bold**`, `*italic*`, `***bold italic***` and `~~strikethrough~~`. A backslash keeps a marker literal (`\*`, `\~`, `\\`). Markers that do not pair up, or that touch a space on the wrong side (`5 * 3`), stay as typed. Nothing else is Markdown: `#`, `_`, links, code and HTML are shown as typed. Headings, lists and links belong in Markdown boxes.
- **Opt-in:** without the flag a string is plain, as before, so existing values never change meaning. The flag may differ between layouts like other constraints, but a value written with markers shows them literally where the flag is off.
- **Rendering:** `ctx.Text` shows the value as `<strong>`, `<em>` and `<s>` inside its node, never as HTML. Style them in the template's CSS, for example `h1 strong { font-weight: 800; }` for a heading that is already semibold. Display-only `fallback` text is shown plain. Where a template shows the value with its own markup, `<FormattedText value={ctx.params.heading} />` renders the same elements, and `plainText(value)` gives the visible text without markers, for anchor titles and other places where formatting cannot show. `ctx.params` holds the saved string with its markers. The starter template formats its headings (contents entries use `plainText`) and its map title (with `<FormattedText>`).
- **Length:** `maxLength` counts the visible characters, not the markers, in validation, the generated field and the inline editor.
- **Inline editing:** the text shows its formatting while you type. Typing a closing marker that matches its opener on the same line converts it: `**word**` turns bold once the second closing `*` is typed, `*word*` italic, `~~word~~` struck through. ⌘B, ⌘I and ⇧⌘X (Ctrl on other systems) toggle the selection, the word at the caret, or the style of the next typed text; the toolbar has the same three buttons. Undo right after a conversion brings the typed markers back as literal text, so a footnote star or `2*3*4` can stay. This editor keeps its own Undo history while typing; each applied edit is still one book Undo entry. Paste inserts plain text, whose markers are kept literally.
- **Other surfaces:** the generated text field and agents (`apply_book_changes`) read and write the saved string with its markers.
